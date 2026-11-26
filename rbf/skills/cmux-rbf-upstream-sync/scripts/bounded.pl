#!/usr/bin/perl
# bounded.pl <seconds> <command …> — run a command in its own process group; after <seconds>, TERM the
# group, then KILL it 10 s later, and exit 124. Otherwise exit with the command's code.
use strict; use warnings; use POSIX ();
my $secs = shift @ARGV or die "usage: bounded.pl <seconds> <command …>\n";
my $pid = fork() // die "fork: $!\n";
if ($pid == 0) { setpgrp(0, 0); exec { $ARGV[0] } @ARGV or do { print STDERR "exec $ARGV[0]: $!\n"; POSIX::_exit(127) }; }
my $timed_out = 0;
local $SIG{ALRM} = sub {
  $timed_out = 1;
  print STDERR "bounded: $secs s passed; stopping process group $pid\n";
  kill 'TERM', -$pid; sleep 10; kill 'KILL', -$pid;
};
alarm $secs;
waitpid($pid, 0);
my $st = $?;
alarm 0;
exit 124 if $timed_out;
exit($st & 127 ? 128 + ($st & 127) : $st >> 8);
