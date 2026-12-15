# s16b app launch: open TextEdit, poll its CPU time every 0.25 s until unchanged for 2 s.
# launch s = gettimeofday at the poll that first saw the final CPU value - gettimeofday before open; cpu = TextEdit CPU s
my $tag = shift;
sub tod { my $b = "\0" x 8; syscall(116, $b, 0) == 0 or return -1; my ($s, $u) = unpack("LL", $b); return $s + $u / 1e6 }
sub cpu { my $l = `/bin/ps -axco time,command | /usr/bin/grep TextEdit`; return undef unless $l =~ /(\d+):(\d+)\.(\d+)/; return $1*60+$2+$3/100 }
my $t0 = tod(); system("/usr/bin/open", "-a", "TextEdit");
my ($last, $same, $n, $tl) = (-1, 0, 0, 0);
while ($n < 480) { select(undef, undef, undef, 0.25); $n++; my $c = cpu(); next unless defined $c;
  if ($c == $last) { $same++; last if $same >= 8 } else { $same = 0; $last = $c; $tl = tod() } }
printf "app%s launch %.2f s cpu %.2f polls %d\n", $tag, $tl - $t0, $last, $n;
