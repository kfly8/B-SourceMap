#!/usr/bin/env perl
# verify-dereferences.pl FILES: puts parentheses around all that is dereferenced, or has a method called on it. This must not
# change what B::Deparse makes of the file.
use v5.38;
use B::SourceMap;
use File::Spec ();
use File::Temp ();
use POSIX ();

my $directory = File::Temp->newdir;
my $failed    = 0;
for my $file (@ARGV) {
    my @lines  = read_lines($file);
    my @places = dereferences_in($file);
    if (!@places) {
        say "FAIL     0 $file: nothing is found, or it cannot be loaded";
        $failed = 1;
        next;
    }
    my ($changed, $count) = with_parentheses(\@places, @lines);
    my ($before, $after)  = map { deparsed($_) } join('', @lines), $changed;
    my $is_same = defined $before && defined $after && $before eq $after;
    printf "%s %5d %s\n", $is_same ? 'ok  ' : 'FAIL', $count, $file;
    $failed ||= !$is_same;
}
exit $failed;

sub read_lines ($file) {
    open my $in, '<:raw', $file or die "$file: $!\n";
    return <$in>;
}

# Each as [ line, column, end_line, end_column ]. In another process, as this one may have loaded the file.
sub dereferences_in ($file) {
    my $pid = open(my $in, '-|') // die "fork: $!\n";
    if (!$pid) {
        open my $out, '>&', \*STDOUT or die $!;
        open $_, '>', '/dev/null' for \*STDOUT, \*STDERR;
        B::SourceMap->start($file);
        my $is_loaded = eval { require File::Spec->rel2abs($file) };
        B::SourceMap->stop;
        say $out join ' ', $_->{operand}->@{ qw(line column end_line end_column) } for $is_loaded ? B::SourceMap->dereferences->@* : ();
        close $out;
        POSIX::_exit(0);
    }
    my %seen;
    return map { [split] } grep { !$seen{$_}++ } <$in>;
}

sub with_parentheses ($places, @lines) {
    my @added;    # each as [ line, column, text ]
    my $count = 0;
    for my $place (@$places) {
        my ($opening, $closing) = parentheses_for($place, @lines) or next;
        push @added, [ $place->@[ 0, 1 ], $opening, 1 ], [ $place->@[ 2, 3 ], $closing, 0 ];
        $count++;
    }
    # From the end to the start. At the same place, what closes comes first.
    for (sort { $b->[0] <=> $a->[0] || $b->[1] <=> $a->[1] || $b->[3] <=> $a->[3] } @added) {
        my ($line, $column, $text) = @$_;
        substr($lines[ $line - 1 ], $column, 0) = $text;
    }
    return join('', @lines), $count;
}

sub parentheses_for ($place, @lines) {
    my ($line, $column, $end_line, $end_column) = @$place;
    my @inside = @lines[ $line - 1 .. $end_line - 1 ];
    my $after  = substr($inside[-1], $end_column, length $inside[-1], '') . ($lines[$end_line] // '');
    my $before = substr $inside[0], 0, $column, '';
    my $text   = join '', @inside;
    # A class, a block with statements, or @ $x, which looks like $y % $x->{a}
    return if $text =~ /\A[\w:']+\z/ && $text ne 'shift' || $text =~ /;/ || $before =~ /[\@%&]\s+\z/;
    return ('{', '}') if $before =~ /(?:[\$\@%#]|(?<!&)&)\z/;
    # (...){a} is something else
    return (' +(', $after =~ /\A(?:\s|#[^\n]*\n)*[\[({]/ ? ')->' : ')');
}

# Nothing when it does not compile
sub deparsed ($source) {
    open my $out, '>:raw', "$directory/source.pm" or die $!;
    print $out qq{#line 1 "source"\n}, $source;
    close $out or die $!;
    my $pid = open(my $in, '-|') // die "fork: $!\n";
    if (!$pid) {
        open STDERR, '>&', \*STDOUT;
        exec $^X, (map { "-I$_" } @INC), '-MO=Deparse,-p,-sC', "$directory/source.pm" or POSIX::_exit(1);
    }
    my $text = join '', grep { !/used only once/ } <$in>;
    close $in or return undef;
    # @$x is the same as @{$x;}
    1 while $text =~ s/\{(\$+[\w:]+);\}/$1/g;
    return $text;
}
