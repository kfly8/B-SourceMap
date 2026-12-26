use v5.38;
use Test2::Require::Threads;
use Test2::V0;
use threads;

use lib 't/lib';
use Compiled qw(write_module);
use B::SourceMap;

my @paths = map { write_module('sub { $_[0] && $_[1] || 1 }') } 1 .. 3;
my sub count ($path, $code = sub { do $path }) { return scalar B::SourceMap->record($path, $code)->@* }

# Test2 has to be loaded before the first thread, which its first test does
is count($paths[0]), 2, 'recorded in the first thread';
is threads->create(sub { count($paths[0]) })->join, 2, 'recorded in another thread';

my $error;
my $count = count($paths[1], sub {
    do $paths[1];
    $error = threads->create(sub {
        do $paths[1];
        eval { count($paths[2]) };
        return $@;
    })->join;
});
is $count, 2, 'what the other thread compiles is left out';
like $error, qr/already recording/, 'one recording at a time';

is count($paths[2]), 2, 'recorded in the first thread again';

done_testing;
