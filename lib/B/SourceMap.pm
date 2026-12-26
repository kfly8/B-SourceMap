package B::SourceMap;
use v5.38;

our $VERSION = "v0.0.1";

use XSLoader;
XSLoader::load(__PACKAGE__, $VERSION);

sub record ($class, $path, $code) {
    _start($path);
    my $loaded = eval { $code->(); 1 };
    my $error  = $@;
    my $found  = _stop();
    die $error unless $loaded;

    my %lines;
    for my $operator (@$found) {
        next if $operator->{unknown} || !defined $operator->{line};
        my $lines = $lines{ $operator->{file} } //= _read_lines($operator->{file});
        next if _is_there($operator, $lines);
        # A "#line" may claim a place that is not the real one.
        delete $operator->@{qw(line column text)};
        $operator->{unknown} = 'other text';
    }
    return $found;
}

sub _read_lines ($path) {
    open my $in, '<:raw', $path or return [];
    local $/ = "\n";
    return [<$in>];
}

sub _is_there ($operator, $lines) {
    my $line = $lines->[ $operator->{line} - 1 ] // return 0;
    return 0 if length $line < $operator->{column};
    return substr($line, $operator->{column}, length $operator->{text}) eq $operator->{text};
}

1;
__END__

=encoding utf-8

=head1 NAME

B::SourceMap - Find where in the source each operator of the optree came from

=head1 SYNOPSIS

    use B::SourceMap;

    my $operators = B::SourceMap->record('/path/to/Price.pm', sub { require Price });

    for my $operator (@$operators) {
        next if $operator->{unknown};
        say "$operator->{op} is $operator->{text} at $operator->{line}:$operator->{column}";
    }
    # and is if at 6:13
    # and is && at 6:24
    # ge is >= at 6:34

=head1 DESCRIPTION

Perl compiles the source into a tree of ops, the optree. An op does not know where it came
from: only the file and the line of its statement are kept. This module fills the gap for
operators such as C<&&>, C<==>, C<+>, C<? :> and C<if>.

The operators are the infix ones for arithmetic, strings, comparisons, bits and logic, with their
assignments such as C<+=> and C<||=>; C<? :>; and the keywords C<if>, C<unless>, C<elsif>, C<while>,
C<until> and C<for (;;)>. A plain C<=> is not one of them, nor are C<..>, C<=~> and C<,>.

It does not parse Perl. It listens while perl itself does, so new syntax does not break it.
F<docs/design.md> explains how.

B<This is an experiment.> The interface will change.

=head2 record

    my $operators = B::SourceMap->record($path, $code);

Runs the code, and returns a reference to an array of the operators compiled meanwhile from the
files whose path ends with C<$path>. The file must not be loaded yet. Each operator is a hash:

=over 4

=item op, address

The name of the op, and its address, as C<${ $op }> of a L<B::OP>. The address is valid as long
as the sub exists.

=item file, line, column, text

The place. The line starts at 1, and the column, in bytes, at 0. The text is what is written
there, which is not always what the op does: perl compiles C<return if !$x> into an C<or>.

=item parent

The index of the nearest operator around this one, if there is one.

=item unknown

Set when the place is not known, to the reason. There is no line, column or text then.
C<in a quote> is an operator that is not in the source, such as the concatenation in C<"a $b">,
or that is inside a string or a pattern.

=back

=head1 LIMITATIONS

=over 4

=item * Compiling runs C<BEGIN> blocks and C<use>, as C<perl -c> does. Do not use it on code you do not trust.

=item * What perl folds away at compile time, such as C<60 * 5>, leaves no op.

=item * Code inside a string C<eval> is skipped.

=item * Prefix operators, such as C<!> and C<++>, are not reported yet.

=item * In C<< $x < $y < $z >>, the place of the second operator is unknown.

=item * One recording at a time, for all the threads. What the other threads compile is left out.

=back

=head1 LICENSE

Copyright (C) kobaken.

This library is free software; you can redistribute it and/or modify
it under the same terms as Perl itself.

=head1 AUTHOR

kobaken E<lt>kentafly88@gmail.comE<gt>

=cut
