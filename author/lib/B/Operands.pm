package B::Operands;
use v5.38;
use B ();

# perl -MO=Operands FILE: prints "ID OP INDEX COUNT" for each variable $::OPERAND_ID that is an operand of an op

my %seen;

sub compile () {
    return sub {
        _look_at(B::main_root(), B::main_cv());
        _look_into(B::main_cv());
        no strict 'refs';
        B::walksymtable(\%main::, 'look_for_operands', sub ($name) { $name !~ /\A(?:O|main|B::Operands)::\z/ }, '');
    };
}

sub B::GV::look_for_operands ($gv) {
    my $cv = $gv->CV;
    _look_into($cv) if $$cv && $cv->isa('B::CV');
    return;
}

# The sub, and those in its pad
sub _look_into ($cv) {
    return if $seen{$$cv}++;
    _look_at($cv->ROOT, $cv) if !$cv->isa('B::SPECIAL') && ${ $cv->ROOT };
    my $list = $cv->PADLIST;
    return if !$list || $list->isa('B::SPECIAL') || !$$list || $cv->CvFLAGS & B::CVf_ISXSUB();
    my $pad = $list->ARRAYelt(1) // return;
    _look_into($_) for grep { $_->isa('B::CV') } $pad->ARRAY;
    return;
}

sub _look_at ($op, $cv) {
    return if !$$op;
    my @kids = _kids_of($op);
    _print_operands($op, $cv, @kids);
    _look_at($_, $cv) for @kids;
    # s/PATTERN/EXPRESSION/e
    _look_at($op->pmreplroot, $cv) if B::class($op) eq 'PMOP' && $op->name eq 'subst' && ref $op->pmreplroot && $op->pmreplroot->isa('B::OP');
    return;
}

sub _kids_of ($op) {
    return if !($op->flags & B::OPf_KIDS());
    my @kids;
    for (my $kid = $op->first; $$kid; $kid = $kid->sibling) {
        push @kids, $kid
    }
    return @kids;
}

sub _print_operands ($op, $cv, @kids) {
    # What the optimizer has left of an op with a single operand is in _id_of
    return if $op->name eq 'null' && @kids == 1;
    my @operands = grep { !_is_mark($_) } @kids;
    shift @operands if _has_more_in_front($op);
    for my $index (0 .. $#operands) {
        my $id = _id_of($operands[$index], $cv) // next;
        say join ' ', $id, $op->name, $index, scalar @operands;
    }
    return;
}

# The handle of print, or TEXT in substr(...) = TEXT
sub _has_more_in_front ($op) {
    return $op->flags & B::OPf_STACKED() if $op->name =~ /\A(?:print|say|prtf)\z/;
    return $op->name eq 'substr' && $op->private & B::OPpSUBSTR_REPL_FIRST();
}

sub _is_mark ($op) { return $op->name eq 'pushmark' || $op->name eq 'null' && B::ppname($op->targ) eq 'pp_pushmark' }

sub _id_of ($op, $cv) {
    $op = $op->first while $op->name =~ /\A(?:null|rv2sv)\z/ && $op->flags & B::OPf_KIDS() && !${ $op->first->sibling };
    return if $op->name !~ /\Agv(?:sv)?\z/;
    my $gv = $op->isa('B::PADOP') ? $cv->PADLIST->ARRAYelt(1)->ARRAYelt($op->padix) : $op->gv;
    return $gv->STASH->NAME eq 'main' && $gv->SAFENAME =~ /\AOPERAND_([0-9]+)\z/ ? $1 : undef;
}

1;
