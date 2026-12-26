=pod

What the documentation shows is what the examples print.

=cut

use v5.38;
use Test2::V0;

use B::SourceMap;

sub read_file ($path) { open my $in, '<', $path or die "$path: $!"; local $/; return <$in> }

my $pod = read_file($INC{'B/SourceMap.pm'}) =~ s/^    //gmr;

for my $name (qw(operators mutants with-b)) {
    my $output = do {
        open my $out, '-|', $^X, (map { "-I$_" } @INC), "eg/$name.pl" or die $!;
        local $/;
        <$out>;
    };
    ok length $output && index($pod, $output) >= 0, $name or diag $output;
}

my $source = join '', map { /\A[0-9](?:  (.*))?\n/ ? ($1 // '') . "\n" : () } split /^/, $pod;
is $source, read_file('eg/lib/Price.pm') =~ s/\n1;\n\z//r, 'the source of Price.pm';

done_testing;
