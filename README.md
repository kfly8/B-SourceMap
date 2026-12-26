[![Actions Status](https://github.com/kfly8/B-SourceMap/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/kfly8/B-SourceMap/actions?workflow=test) [![MetaCPAN Release](https://badge.fury.io/pl/B-SourceMap.svg)](https://metacpan.org/release/B-SourceMap)
# NAME

B::SourceMap - Find where in the source each operator of the optree came from

# SYNOPSIS

```perl
use B::SourceMap;

my $operators = B::SourceMap->record('/path/to/Price.pm', sub { require Price });

for my $operator (@$operators) {
    next if $operator->{unknown};
    say "$operator->{op} is $operator->{text} at $operator->{line}:$operator->{column}";
}
# and is if at 6:13
# and is && at 6:24
# ge is >= at 6:34
```

# DESCRIPTION

Perl compiles the source into a tree of ops, the optree. An op does not know where it came
from: only the file and the line of its statement are kept. This module fills the gap for
operators such as `&&`, `==`, `+`, `? :` and `if`.

The operators are the infix ones for arithmetic, strings, comparisons, bits and logic, with their
assignments such as `+=` and `||=`; `? :`; and the keywords `if`, `unless`, `elsif`, `while`,
`until` and `for (;;)`. A plain `=` is not one of them, nor are `..`, `=~` and `,`.

It does not parse Perl. It listens while perl itself does, so new syntax does not break it.
`docs/design.md` explains how.

**This is an experiment.** The interface will change.

## record

```perl
my $operators = B::SourceMap->record($path, $code);
```

Runs the code, and returns a reference to an array of the operators compiled meanwhile from the
files whose path ends with `$path`. The file must not be loaded yet. Each operator is a hash:

- op, address

    The name of the op, and its address, as `${ $op }` of a [B::OP](https://metacpan.org/pod/B%3A%3AOP). The address is valid as long
    as the sub exists.

- file, line, column, text

    The place. The line starts at 1, and the column, in bytes, at 0. The text is what is written
    there, which is not always what the op does: perl compiles `return if !$x` into an `or`.

- parent

    The index of the nearest operator around this one, if there is one.

- unknown

    Set when the place is not known, to the reason. There is no line, column or text then.
    `in a quote` is an operator that is not in the source, such as the concatenation in `"a $b"`,
    or that is inside a string or a pattern.

# LIMITATIONS

- Compiling runs `BEGIN` blocks and `use`, as `perl -c` does. Do not use it on code you do not trust.
- What perl folds away at compile time, such as `60 * 5`, leaves no op.
- Code inside a string `eval` is skipped.
- Prefix operators, such as `!` and `++`, are not reported yet.
- In `$x < $y < $z`, the place of the second operator is unknown.
- One recording at a time, for all the threads. What the other threads compile is left out.

# LICENSE

Copyright (C) kobaken.

This library is free software; you can redistribute it and/or modify
it under the same terms as Perl itself.

# AUTHOR

kobaken <kentafly88@gmail.com>
