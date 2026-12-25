#!/usr/bin/perl
# Rule 24: a /// doc comment is allowed only directly above a declaration at type, extension or file scope.
# A /// inside any function, closure, getter or other body (even one nested in a local type) is a finding.
# Scope-aware, because a regex cannot tell a method body from a nested type: it tracks braces, skipping strings and comments.
# Usage: doc-in-body.pl [--count] FILE...    prints `path:line` per finding (exit 1 when any), or `count<TAB>path` per file with --count.
use strict; use warnings;
my $count_mode = 0;
@ARGV = grep { $_ eq '--count' ? ($count_mode = 1, 0) : 1 } @ARGV;
my $TYPE = qr/^(?:struct|class|enum|actor|protocol|extension)$/;
my $KW = qr/\b(struct|class|enum|actor|protocol|extension|func|init|deinit|subscript|var|let|if|for|while|switch|guard|else|do|catch|defer|repeat|case|get|set|willSet|didSet)\b/;
sub kind_of { my ($buf) = @_; my $last = ''; while ($buf =~ /$KW/g) { $last = $1 } return $last =~ $TYPE ? 'type' : 'body' }
sub scan {
  my ($path) = @_;
  open my $fh, '<:raw', $path or die "doc-in-body: cannot read $path: $!\n";
  local $/; my $src = <$fh>; close $fh;
  my ($n, $i, $line, @stack, $buf, $bol, @hits) = (length $src, 0, 1, (), '', 1);
  while ($i < $n) {
    my $c = substr($src, $i, 1);
    if ($c eq "\n") { $line++; $bol = 1; $buf .= ' '; $i++; next }
    if ($bol && ($c eq ' ' || $c eq "\t")) { $i++; next }
    if ($bol && substr($src, $i, 3) eq '///' && substr($src, $i, 4) ne '////') {
      push @hits, $line if grep { $_ eq 'body' } @stack;
      my $e = index($src, "\n", $i); $i = $e < 0 ? $n : $e; next;
    }
    $bol = 0;
    if (substr($src, $i, 2) eq '//') { my $e = index($src, "\n", $i); $i = $e < 0 ? $n : $e; next }
    if (substr($src, $i, 2) eq '/*') {
      my $d = 1; $i += 2;
      while ($i < $n && $d) {
        my $two = substr($src, $i, 2);
        if ($two eq '/*') { $d++; $i += 2 } elsif ($two eq '*/') { $d--; $i += 2 }
        else { $line++ if substr($src, $i, 1) eq "\n"; $i++ }
      }
      next;
    }
    if (substr($src, $i, 12) =~ m{^(#+)/}) {              # an extended regex literal: #/ ... /#, quotes inside are not strings
      my $close = '/' . $1; $i += length($1) + 1;
      while ($i < $n && substr($src, $i, length $close) ne $close) { $line++ if substr($src, $i, 1) eq "\n"; $i++ }
      $i += length $close; $buf .= ' "" '; next;
    }
    if (substr($src, $i, 12) =~ /^(#*)("""|")/) {
      my ($h, $q) = ($1, $2); my $close = $q . $h; $i += length($h . $q);
      while ($i < $n) {
        if (substr($src, $i, length $close) eq $close) { $i += length $close; last }
        if (substr($src, $i, 1) eq '\\' && ($h eq '' || substr($src, $i, 1 + length $h) eq '\\' . $h)) {
          $i += 1 + length $h;
          if ($i < $n && substr($src, $i, 1) eq '(') {
            my $d = 1; $i++;
            while ($i < $n && $d) {
              my $ch = substr($src, $i, 1);
              if ($ch eq '(') { $d++ } elsif ($ch eq ')') { $d-- } elsif ($ch eq "\n") { $line++ }
              $i++;
            }
          } elsif ($i < $n) { $line++ if substr($src, $i, 1) eq "\n"; $i++ }
          next;
        }
        $line++ if substr($src, $i, 1) eq "\n";
        $i++;
      }
      $buf .= ' "" '; next;
    }
    if ($c eq '{') { push @stack, kind_of($buf); $buf = '' }
    elsif ($c eq '}') { pop @stack; $buf = '' }
    elsif ($c eq ';') { $buf = '' }
    else { $buf .= $c }
    $i++;
  }
  return @hits;
}
my $total = 0;
for my $p (@ARGV) {
  my @h = scan($p);
  $total += @h;
  if ($count_mode) { printf "%d\t%s\n", scalar(@h), $p if @h }
  else { print "$p:$_\n" for @h }
}
exit($total ? 1 : 0);
