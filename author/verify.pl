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
#<<<
my %SAME = (
    '==' => '!=', '!=' => '==', '<=>' => '==', qw(eq ne ne eq cmp eq),
    '<' => '>=', '>=' => '<', '>' => '<=', '<=' => '>', qw(lt ge ge lt gt le le gt),
    '+' => '-', '-' => '+', '.' => '-', '*' => '/', '/' => '*', '%' => '*', 'x' => '*', '|' => '^', '^' => '|',
    '+=' => '-=', '-=' => '+=', '.=' => '-=', '*=' => '/=', '/=' => '*=', '%=' => '*=', '|=' => '^=', '^=' => '|=', '&=' => '|=',
    '||' => '//', '//' => '||', '||=' => '&&=', '&&=' => '||=', '//=' => '||=',
    qw(if unless unless if while until until while),
);
#>>>

my %total;
for my $file (@ARGV) {
    my ($path) = grep { -f } map { "$_/$file" } @INC or next;
    my $source = do { local (@ARGV, $/) = $path; <> };
    my @operators = grep { ($_->{unknown} // '') ne 'in a quote' } my @all = compile($file, $source);
    my @places = grep { !$all[$_]{unknown} } 0 .. $#all;
    @places = grep { defined } (shuffle @places)[ 0 .. $LIMIT - 1 ] if $LIMIT;

    my %count  = (operators => scalar @operators, unknown => scalar(grep { $_->{unknown} } @operators), right => 0, unconfirmed => 0);
    my @starts = line_starts($source);
    my @report;
    for my $index (@places) {
        my @reasons = grep { defined } check($file, $source, $starts[ ($all[$index]{line}) - 1 ] + $all[$index]{column}, \@all, $index);
        if (@reasons) {
            $count{unconfirmed}++;
            push @report, sprintf '    %s %d:%d %s (%s)', @{ $all[$index] }{ qw(op line column text) }, join '; ', @reasons
        } else {
            $count{right}++
        }
    }
    my $ops;
    for my $index (@places) {
        next if $all[$index]{text} =~ /^(?:if|unless|elsif|while|until|for|foreach)$/;
        my $expression = $all[$index]{expression};
        if (!$expression) {
            $count{no_expression}++;
            push @report, sprintf '    %s %d:%d no expression', @{ $all[$index] }{ qw(text line column) };
            next
        }
        $ops //= ${ (compile($file, $source, 1))[0] // \"" };
        my $at     = $starts[ $all[$index]{line} - 1 ] + $all[$index]{column};
        my $reason = check_expression($file, $source, \@all, $index, $ops, $at, map { $starts[ $expression->{"${_}line"} - 1 ] + $expression->{"${_}column"} } '', 'end_');
        if ($reason) {
            $count{expressions_unconfirmed}++;
            push @report, sprintf '    expression of %s %d:%d %s', @{ $all[$index] }{ qw(text line column) }, $reason
        } else {
            $count{expressions}++
        }
    }
    for my $index (@places) {
        next if $all[$index]{text} !~ /^(?:\?|if|unless|elsif|while|until|for|foreach)$/;
        my $condition = $all[$index]{condition};
        if (!$condition) {
            $count{no_condition}++;
            push @report, sprintf '    %s %d:%d no condition', @{ $all[$index] }{ qw(text line column) };
            next
        }
        $ops //= ${ (compile($file, $source, 1))[0] // \"" };
        my $reason = check_condition($file, $source, \@all, $index, $ops, map { $starts[ $condition->{"${_}line"} - 1 ] + $condition->{"${_}column"} } '', 'end_');
        if ($reason) {
            $count{conditions_unconfirmed}++;
            push @report, sprintf '    condition of %s %d:%d %s', @{ $all[$index] }{ qw(text line column) }, $reason
        } else {
            $count{conditions}++
        }
    }
    say join '  ', $file, map { "$_ $count{$_}" } qw(operators unknown right unconfirmed);
    say for @report;
    $total{$_} += $count{$_} for keys %count;
}
say join '  ', 'TOTAL', map { "$_ " . ($total{$_} // 0) } qw(operators unknown right unconfirmed conditions conditions_unconfirmed no_condition expressions expressions_unconfirmed no_expression);
die "No operator at all\n" if !$total{operators};

# In a child, so that nothing of the changed code stays here
sub compile ($file, $source, $wants_ops = 0) {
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
        my $found = B::SourceMap::_stop();
        # In the source, and not in the file: the numbers of _stop are not for others
        my $lines = [ split /^/, $source ];
        B::SourceMap::_trim($_, $lines) for grep { !$_->{unknown} } @$found;
        store_fd($wants_ops ? [ \(my $names = all_ops($file)) ] : $found, $write);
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

# The condition starts and ends where it should when it can have parentheses that change nothing, and
# when all of it is an operand of what is written in front of these
sub check_condition ($file, $source, $before, $index, $ops, $start, $end) {
    my $text = substr $source, $start, $end - $start;

    my sub with ($new) { return substr($source, 0, $start) . $new . substr($source, $end) }

    return 'other ops with parentheses' if ${ (compile($file, with("+($text)"), 1))[0] // \"" } ne $ops;
    # while (<$fh>) means something else than while (0 | <$fh>)
    return if $text =~ /\A<[^<>]*>\z/;
    my @after = compile($file, with("+($TERM ($text))"));
    return 'does not compile the same' if @after != @$before + 1;
    my ($new) = splice @after, $index + 1, 1;
    return 'not all of the condition' if kind($new) ne 'bit_or' || ($new->{parent} // -1) != $index;
    return 'changed elsewhere' if grep { kind($before->[$_]) ne kind($after[$_]) } 0 .. $#$before;
    # The others, such as "defined", are not operators here. This only sees the code of a sub.
    my $count   = sub ($ops) { return scalar(() = $ops =~ /\b(?:and|or|cond_expr|lineseq)>n?bit_or\b/g) };
    my $changed = ${ (compile($file, with("+($TERM ($text))"), 1))[0] // \"" };
    return 'the operand of another op' if $changed =~ tr/ // != $ops =~ tr/ // && $count->($changed) != $count->($ops) + 1;
    return;
}

# The same for an operator with its operands: the new operator has to be right around this one
sub check_expression ($file, $source, $before, $index, $ops, $at, $start, $end) {
    my $text = substr $source, $start, $end - $start;

    my sub with ($new) { return substr($source, 0, $start) . $new . substr($source, $end) }

    return 'other ops with parentheses' if ${ (compile($file, with("+($text)"), 1))[0] // \"" } ne $ops;
    # Neither "abs" of abs $x + $y
    my $operator = $before->[$index]{text};
    if ($operator ne '?' && $operator ne 'x') {
        my ($left, $right) = (substr($text, 0, $at - $start), substr($text, $at - $start + length $operator));
        return 'other ops with parentheses around the operands' if ${ (compile($file, with("+(($left) $operator ($right))"), 1))[0] // \"" } ne $ops;
    }
    my @after = compile($file, with("+($TERM ($text))"));
    return 'does not compile the same' if @after != @$before + 1;
    my ($new) = splice @after, $index, 1;
    return 'not around the operator' if kind($new) ne 'bit_or' || ($after[$index]{parent} // -1) != $index || ($new->{parent} // -1) != ($before->[$index]{parent} // -1);
    return 'changed elsewhere' if grep { kind($before->[$_]) ne kind($after[$_]) } 0 .. $#$before;
    return;
}

# The names of all the ops of all the subs of a file, each behind the one of the op around it
sub all_ops ($file) {
    require B;
    my (%seen, @names);

    my sub walk ($op, $parent) {
        return if !$$op;
        push @names, $parent . '>' . $op->name;
        $parent = $op->name if $op->name ne 'null';
        if ($op->flags & B::OPf_KIDS()) {
            for (my $kid = $op->first; $$kid; $kid = $kid->sibling) {
                __SUB__->($kid, $parent)
            }
        }
    }

    my sub add ($cv) {
        return if $seen{$$cv}++ || ref $cv ne 'B::CV' || !$cv->can('FILE') || ($cv->FILE // '') !~ /\Q$file\E\z/;
        push @names, 'sub';
        walk($cv->ROOT, '') if ${ $cv->ROOT };
        my $pads = $cv->PADLIST;
        return if ref $pads ne 'B::PADLIST' || !$pads->MAX;
        __SUB__->($_) for grep { ref eq 'B::CV' } ($pads->ARRAY)[1]->ARRAY;
    }

    my sub visit ($stash, $name) {
        return if $seen{$stash}++;
        no strict 'refs';
        for my $key (sort keys %$stash) {
            if ($key =~ /::\z/) {
                __SUB__->(\%{"$name$key"}, "$name$key") if $key ne 'main::';
                next
            }
            my $code = ref \$stash->{$key} eq 'GLOB' ? *{ $stash->{$key} }{CODE} : ref $stash->{$key} eq 'CODE' ? $stash->{$key} : undef;
            add(B::svref_2object($code)) if $code;
        }
    }

    visit(\%main::, '');
    return join ' ', @names;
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
        return if kind($after->[$spot]) eq $op && is_in_front($before, $after, $index, $spot);
        last if !$spot || kind($before->[ $spot - 1 ]) ne $op;
    }
    return 'inserted elsewhere';
}

# Whether the new op is this one, in front of all that is in the op of the place
sub is_in_front ($before, $after, $index, $spot) {
    my $outer = $spot;
    $outer-- while $outer - 1 > $index && ($after->[$outer]{parent} // -1) == $outer - 1;
    return ($after->[$outer]{parent} // -1) == $index
        && !grep { kind($before->[$_]) ne kind($after->[ $_ + 1 ]) } $spot .. $#$before;
}
