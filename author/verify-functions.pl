#!/usr/bin/env perl
# verify-functions.pl FILES: puts a variable of its own in the place of each operand. Then that function must have this variable as
# the same operand.
use v5.38;
use B::SourceMap;
use File::Basename qw(dirname);
use File::Spec ();
use File::Temp ();
use POSIX ();

my $library   = File::Spec->rel2abs(dirname(__FILE__) . '/lib');
my $directory = File::Temp->newdir;
my $failed    = 0;
for my $file (@ARGV) {
    my @lines    = read_lines($file);
    my @operands = operands_in($file);
    my ($right, $unseen, @wrong) = (0, 0);
    while (@operands) {
        my ($now, $later) = without_nested(@operands);
        @operands = @$later;
        my $found = operands_after(with_variables($now, @lines));
        for my $id (keys @$now) {
            my $operand = $now->[$id];
            if (!$found) {
                push @wrong, "does not compile" if !$id
            } elsif (!$found->{$id}) {
                $unseen++
            } elsif (is_expected($found->{$id}, $operand)) {
                $right++
            } else {
                push @wrong, "line $operand->{line}: $operand->{op} $operand->{index} of $operand->{count}, but found $found->{$id}"
            }
        }
    }
    printf "%s %5d, %d unseen, %s\n", @wrong || !$right ? 'FAIL' : 'ok  ', $right, $unseen, $file;
    say "    $_" for @wrong;
    $failed ||= @wrong || !$right;
}
exit($failed ? 1 : 0);

sub is_expected ($found, $operand) {
    # Perl makes "$x" of join ',', $x, or a part of a longer string
    return 1 if $operand->{op} eq 'join' && $operand->{index} == 1 && $operand->{count} == 2 && $found =~ /\A(?:stringify|multiconcat) /;
    # A pattern with variables is an operand of the op, too. That of tr is next to the op.
    return 1 if $operand->{op} =~ /\A(?:match|subst|transr?)\z/ && $found =~ /\A(?:$operand->{op} 0 |null 0 2\z)/;
    return $found eq join ' ', $operand->@{ qw(op index count) };
}

sub read_lines ($file) {
    open my $in, '<:raw', $file or die "$file: $!\n";
    return <$in>;
}

# In another process, as this one may have loaded the file
sub operands_in ($file) {
    my $pid = open(my $in, '-|') // die "fork: $!\n";
    if (!$pid) {
        open my $out, '>&', \*STDOUT or die $!;
        open $_, '>', '/dev/null' for \*STDOUT, \*STDERR;
        B::SourceMap->start($file);
        my $is_loaded = eval { require File::Spec->rel2abs($file) };
        B::SourceMap->stop;
        for my $function ($is_loaded ? B::SourceMap->functions->@* : ()) {
            my @places = $function->{operands}->@*;
            for my $index (grep { $places[$_]{line} } 0 .. $#places) {
                say $out join ' ', $places[$index]->@{ qw(line column end_line end_column) }, $function->{op}, $index, scalar @places;
            }
        }
        close $out;
        POSIX::_exit(0);
    }
    my %seen;
    my @found = map { my %operand; @operand{ qw(line column end_line end_column op index count) } = split; \%operand } grep { !$seen{$_}++ } <$in>;
    return sort { $a->{line} <=> $b->{line} || $a->{column} <=> $b->{column} } @found;
}

# Those that are not inside of another one, and the others
sub without_nested (@operands) {
    my (@now, @later);
    for my $operand (@operands) {
        my $last      = $now[-1];
        my $is_nested = $last && ($operand->{line} <=> $last->{end_line} || $operand->{column} <=> $last->{end_column}) < 0;
        push @{ $is_nested ? \@later : \@now }, $operand;
    }
    return (\@now, \@later);
}

sub with_variables ($operands, @lines) {
    for my $id (reverse keys @$operands) {
        my ($line, $column, $end_line, $end_column) = $operands->[$id]->@{ qw(line column end_line end_column) };
        my $inside = join '', @lines[ $line - 1 .. $end_line - 1 ];
        my $after  = substr $lines[ $end_line - 1 ], $end_column;
        my $before = substr $lines[ $line - 1 ], 0, $column;
        # What declares a variable has to stay, and so has the start of a here-document
        my $text = substr $inside, $column, length($inside) - $column - length $after;
        next if $text =~ /\b(?:my|our|state|local)\b|<<~?["'A-Z_a-z]/;
        @lines[ $line - 1 .. $end_line - 1 ] = ($before . "\$::OPERAND_$id" . "\n" x ($end_line - $line) . $after, ('') x ($end_line - $line));
    }
    return join '', @lines;
}

# By the number of the variable, or nothing when it does not compile
sub operands_after ($source) {
    open my $out, '>:raw', "$directory/source.pm" or die $!;
    print $out $source;
    close $out or die $!;
    my $pid = open(my $in, '-|') // die "fork: $!\n";
    if (!$pid) {
        open STDERR, '>', $ENV{SHOW_ERRORS} // '/dev/null';
        exec $^X, (map { "-I$_" } $library, @INC), '-MO=Operands', "$directory/source.pm" or POSIX::_exit(1);
    }
    my %found = map { /\A([0-9]+) (.*)/ } <$in>;
    return close $in ? \%found : undef;
}
