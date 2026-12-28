#!/usr/bin/env perl
# survey.pl <part> <parts>: maps the modules that are installed, each in its own process, and
# lists the operators whose place is unknown. Run several parts at once: survey.pl 0 3 & survey.pl 1 3 & ...
use v5.38;
use B::SourceMap;
use Config;
use File::Find ();
use POSIX ();

my ($part, $parts) = (@ARGV, 0, 1);

my %files;
for my $root (@Config{ qw(privlibexp sitelibexp) }) {
    File::Find::find({ no_chdir => 1, wanted => sub { $files{ s/^\Q$root\E\///r } = $_ if /\.pm\z/ } }, $root);
}
my @files = sort grep { !/^(?:\Q$Config{archname}\E|unicore|CORE)\b|Win32|VMS/ } keys %files;

my ($operators, $unknown, $modules) = (0, 0, 0);
for my $file (map { $files[$_] } grep { $_ % $parts == $part } 0 .. $#files) {
    pipe my $read, my $write or die $!;
    my $pid = fork // die $!;
    if (!$pid) {
        open STDOUT, '>', '/dev/null';
        open STDERR, '>', '/dev/null';
        alarm 5;
        my $found = eval { B::SourceMap->record("/$file", sub { require $file }) } // POSIX::_exit(0);
        my @here  = grep { ($_->{unknown} // '') ne 'in a quote' } @$found;
        say $write scalar @here;
        say $write "$file:", $_->{near} // '?', " $_->{op}: $_->{unknown}" for grep { $_->{unknown} } @here;
        close $write;
        POSIX::_exit(0);
    }
    close $write;
    my ($count, @lost) = <$read>;
    waitpid $pid, 0;
    next if !defined $count;    # it does not load here
    chomp($count, @lost);
    $modules++;
    $operators += $count;
    $unknown   += @lost;
    say for @lost;
}
say "modules $modules  operators $operators  unknown $unknown";
