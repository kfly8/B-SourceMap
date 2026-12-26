#!/usr/bin/env perl
# verify.pl Module/File.pm...: changes the source at each place that B::SourceMap gives, compiles
# it again, and requires that exactly the op of that place is what changed.
use v5.38;
use B::SourceMap;
use List::Util qw(shuffle);
use POSIX ();
use Storable qw(store_fd fd_retrieve);

my $LIMIT = $ENV{LIMIT};    # how many places of each file, at random
my $TERM  = 'time() |';     # put at the start of an operand, it becomes the operand's outermost op

# An operator of the same precedence, so that the shape of the expression stays
my %SAME = (
    '==' => '!=', '!=' => '==', '<=>' => '==', qw(eq ne ne eq cmp eq),
    '<' => '>=', '>=' => '<', '>' => '<=', '<=' => '>', qw(lt ge ge lt gt le le gt),
    '+' => '-', '-' => '+', '.' => '-', '*' => '/', '/' => '*', '%' => '*', 'x' => '*', '|' => '^', '^' => '|',
    '+=' => '-=', '-=' => '+=', '.=' => '-=', '*=' => '/=', '/=' => '*=', '%=' => '*=', '|=' => '^=', '^=' => '|=', '&=' => '|=',
    '||' => '//', '//' => '||', '||=' => '&&=', '&&=' => '||=', '//=' => '||=',
    qw(if unless unless if while until until while),
);

my %total;
for my $file (@ARGV) {
    my ($path) = grep { -f } map { "$_/$file" } @INC or next;
    my $source = do { local (@ARGV, $/) = $path; <> };
    my @operators = grep { ($_->{unknown} // '') ne 'in a quote' } my @all = compile($file, $source);
    my @places    = grep { !$all[$_]{unknown} } 0 .. $#all;
    @places = grep { defined } (shuffle @places)[0 .. $LIMIT - 1] if $LIMIT;

    my %count = (operators => scalar @operators, unknown => scalar(grep { $_->{unknown} } @operators), right => 0, unconfirmed => 0);
    my @starts = line_starts($source);
    my @report;
    for my $index (@places) {
        my @reasons = grep { defined } check($file, $source, $starts[($all[$index]{line}) - 1] + $all[$index]{column}, \@all, $index);
        if (@reasons) { $count{unconfirmed}++; push @report, sprintf '    %s %d:%d %s (%s)', @{ $all[$index] }{qw(op line column text)}, join '; ', @reasons }
        else          { $count{right}++ }
    }
    say join '  ', $file, map { "$_ $count{$_}" } qw(operators unknown right unconfirmed);
    say for @report;
    $total{$_} += $count{$_} for keys %count;
}
say join '  ', 'TOTAL', map { "$_ " . ($total{$_} // 0) } qw(operators unknown right unconfirmed);
die "No operator at all\n" if !$total{operators};

# In a child, so that nothing of the changed code stays here
sub compile ($file, $source) {
    pipe my $read, my $write or die $!;
    my $pid = fork // die $!;
    if (!$pid) {
        open STDOUT, '>', '/dev/null';
        open STDERR, '>', '/dev/null';
        alarm 5;
        local @INC = (sub ($self, $wanted) { return if $wanted ne $file; my $copy = $source; open my $in, '<', \$copy; return $in }, @INC);
        # Not stop, which would look for the text in the file: the source is not the one of the file
        B::SourceMap->start($file);
        eval { require $file };
        store_fd(B::SourceMap::_stop(), $write);
        close $write;
        POSIX::_exit(0);
    }
    close $write;
    my $operators = eval { fd_retrieve($read) } // [];
    waitpid $pid, 0;
    return @$operators;
}

# Returns nothing when one of the changes confirms the place, and else why each of them did not
sub check ($file, $source, $start, $before, $index) {
    my $text = $before->[$index]{text};
    my $end  = $start + length $text;
    return 'other text' if substr($source, $start, length $text) ne $text;

    my @reasons;
    if (my $other = $SAME{$text}) {
        my @after = compile($file, substr($source, 0, $start) . $other . substr($source, $end));
        push @reasons, replaced($before, \@after, $index) // return;
    }
    if ($text =~ /^(?:&&|\|\||\/\/|\?|and|or)$/) {
        my @after = compile($file, substr($source, 0, $end) . " $TERM " . substr($source, $end));
        push @reasons, inserted($before, \@after, $index, 'bit_or') // return;
    }
    # Not the same precedence, but the operand may be an assignment, which allows nothing else
    if (my $other = { and => 'or', or => 'xor' }->{$text}) {
        my @after = compile($file, substr($source, 0, $start) . $other . substr($source, $end));
        push @reasons, replaced($before, \@after, $index) // return;
    }
    if ($text eq '&') {
        my @after = compile($file, substr($source, 0, $end) . ' time() - ' . substr($source, $end));
        push @reasons, inserted($before, \@after, $index, 'subtract') // return;
    }
    if ($text =~ /^(?:if|unless|elsif|while|until)$/ && substr($source, $end) =~ /\A(?:\s|#.*\n)*\(/) {
        my $inside = $end + $+[0];
        my @after  = compile($file, substr($source, 0, $inside) . ' time() or ' . substr($source, $inside));
        push @reasons, inserted($before, \@after, $index, 'or') // return;
    }
    return @reasons ? @reasons : 'no way to check it';
}

sub line_starts ($source) { my @starts = (0); push @starts, pos $source while $source =~ /\n/g; return @starts }

# Perl moves "!" out of the operands, which turns "and" into "or"; "use v5.28" renames the bitwise ones
sub kind ($operator) { return $operator->{op} =~ /^(?:and|or)$/ ? 'logic' : $operator->{op} =~ s/^nbit/bit/r }

sub replaced ($before, $after, $index) {
    return 'does not compile the same' if @$before != @$after;
    my @differ = grep { $before->[$_]{op} ne $after->[$_]{op} } 0 .. $#$before;
    return "@differ" eq $index ? undef : "changed (@differ)";
}

# One more op, at the very start of the right operand of the op of the place
sub inserted ($before, $after, $index, $op) {
    return 'does not compile the same' if @$after != @$before + 1;
    $op = 'logic' if $op eq 'or';
    my $spot = 0;
    $spot++ while $spot < @$before && kind($before->[$spot]) eq kind($after->[$spot]);
    for (; $spot >= 0; $spot--) {
        if (kind($after->[$spot]) eq $op) {
            my $outer = $spot;
            $outer-- while $outer - 1 > $index && ($after->[$outer]{parent} // -1) == $outer - 1;
            return if ($after->[$outer]{parent} // -1) == $index
                && !grep { kind($before->[$_]) ne kind($after->[$_ + 1]) } $spot .. $#$before;
        }
        last if !$spot || kind($before->[$spot - 1]) ne $op;
    }
    return 'inserted elsewhere';
}
