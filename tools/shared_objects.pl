#!/usr/bin/perl
# Lists every object that more than one task could reach without being
# handed it, and compares the list with tests/shared_objects.allow.  Any
# difference fails.
#
# What is listed, from every .ads and .adb under src/ and spark/:
#   - every variable declared at the level of a package, spec or body,
#     private part included, nested packages included (anything a task
#     calling into the package can reach);
#   - every single protected object ("protected Name is") and every
#     single task object ("task Name") declared at that level.
# Objects of a protected type declared at package level are variables and
# are listed by the first rule.  Constants, exceptions, renamings, types
# and subprograms are not objects.  Declarations inside subprogram, task,
# protected and entry bodies, records and declare blocks are local and are
# not listed.
#
# The method is deliberately strict and blind to reachability: it does not
# try to decide which task reaches what -- a package level object is
# reachable from every task that calls into its package -- so every one is
# listed, and a new one cannot appear without a line in the allow file
# saying why it may be shared.
#
# How: one pass of a small Ada lexer (comments, string and character
# literals recognised and dropped), then a stack of scopes driven by the
# tokens: "package"/"procedure"/"function"/"entry"/"task"/"protected"
# headers open a scope at their "is" (not at "is new", "is separate", "is
# abstract", "is null", "is <>", "is (" -- those are declarations),
# "declare", "begin" (a statement block), "accept ... do" and "record"
# open one too; "end" closes one, except "end if/loop/case/select/return".
# A declaration "Name {, Name} : ... ;" whose innermost scope is a package
# (and not past the package body's "begin") is an object unless the word
# after ":" is "constant" or "exception" (or "aliased constant"), or it
# "renames".
#
# Output lines are "<file>:<Name>"; the allow file has those lines, each
# followed by "  # why it may be shared".
#
# Usage: tools/shared_objects.pl            check, exit 1 on any difference
#        tools/shared_objects.pl --list     print the current list
use strict;
use warnings;
use File::Find;

my $root = $0;
$root =~ s{/tools/[^/]+$}{};
$root = '.' if $root eq $0;
chdir $root or die "cannot chdir to $root\n";

my @files;
find(sub { push @files, $File::Find::name if /\.ad[sb]$/ }, 'src', 'spark');
@files = sort @files;

my %found;
for my $file (@files) {
    open my $fh, '<', $file or die "$file: $!\n";
    local $/;
    my $text = <$fh>;
    close $fh;
    $main::current = $file;
    for my $name (objects($text)) {
        $found{"$file:$name"} = 1;
    }
}

if (@ARGV && $ARGV[0] eq '--list') {
    print "$_\n" for sort keys %found;
    exit 0;
}

my %allowed;
open my $allow, '<', 'tests/shared_objects.allow'
  or die "tests/shared_objects.allow: $!\n";
while (my $line = <$allow>) {
    next if $line =~ /^\s*(#|$)/;
    $line =~ s/\s*#.*//;
    $line =~ s/\s+$//;
    $allowed{$line} = 1;
}
close $allow;

my @new = grep { !$allowed{$_} } sort keys %found;
my @gone = grep { !$found{$_} } sort keys %allowed;
print "shared object not in tests/shared_objects.allow: $_\n" for @new;
print "allowed shared object no longer in the source: $_\n" for @gone;
if (@new || @gone) {
    print "FAIL shared objects: ", scalar(@new), " new, ", scalar(@gone),
      " gone\n";
    exit 1;
}
print "ok   shared objects: ", scalar(keys %found), " listed, all allowed\n";
exit 0;

sub lex {
    my ($text) = @_;
    my @tokens;
    my $n = length $text;
    my $i = 0;
    my $prev = '';
    while ($i < $n) {
        my $c = substr($text, $i, 1);
        if ($c =~ /\s/) { $i++; next; }
        if (substr($text, $i, 2) eq '--') {
            my $e = index($text, "\n", $i);
            $i = $e < 0 ? $n : $e + 1;
            next;
        }
        if ($c eq '"') {
            my $j = $i + 1;
            while ($j < $n) {
                if (substr($text, $j, 1) eq '"') {
                    if (substr($text, $j + 1, 1) eq '"') { $j += 2; next; }
                    last;
                }
                $j++;
            }
            push @tokens, '"str"';
            $prev = '"str"';
            $i = $j + 1;
            next;
        }
        if ($c eq "'") {
            # x'c' is a character literal; Name'('c') is a qualified
            # expression, and Name'Attr an attribute (never 'x' after it).
            if ($i + 2 < $n && substr($text, $i + 2, 1) eq "'"
                && !(substr($text, $i + 1, 1) eq "(" && $prev =~ /^[A-Za-z0-9_)\]]/)) {
                push @tokens, "'chr'";
                $prev = "'chr'";
                $i += 3;
                next;
            }
            push @tokens, "'";
            $prev = "'";
            $i++;
            next;
        }
        if ($c =~ /[A-Za-z_]/) {
            my ($w) = substr($text, $i) =~ /^([A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)*)/;
            push @tokens, $w;
            $prev = $w;
            $i += length $w;
            next;
        }
        if ($c =~ /[0-9]/) {
            my ($w) = substr($text, $i) =~ /^([0-9][0-9A-Za-z_.#]*)/;
            push @tokens, $w;
            $prev = $w;
            $i += length $w;
            next;
        }
        my $two = substr($text, $i, 2);
        if ($two =~ /^(:=|=>|\.\.|<>|\/=|<=|>=|\*\*)$/) {
            push @tokens, $two;
            $prev = $two;
            $i += 2;
            next;
        }
        push @tokens, $c;
        $prev = $c;
        $i++;
    }
    return @tokens;
}

sub objects {
    my ($text) = @_;
    my @tokens = lex($text);
    my @scope;          # [kind, begun]
    my @found;
    my $pending = '';   # a header seen, waiting for its "is" or ";"
    my $depth = 0;      # parentheses and brackets
    my @statement;      # tokens of the current declaration, depth 0 only
    my $colon_seen = -1;
    my $in_package = sub {
        return @scope && $scope[-1][0] =~ /^package/ && !$scope[-1][1];
    };
    for (my $i = 0; $i < @tokens; $i++) {
        my $t = $tokens[$i];
        my $l = lc $t;
        if ($t eq '(' || $t eq '[') { $depth++; push @statement, '('; next; }
        if ($t eq ')' || $t eq ']') { $depth-- if $depth > 0; next; }
        next if $depth > 0;

        if ($l =~ /^(package|procedure|function|entry|task|protected)$/
            && $pending eq ''
            && !(@statement && lc($statement[-1]) =~ /^(access|with)$/)) {
            my $next = lc($tokens[$i + 1] // '');
            if ($l eq 'task' || $l eq 'protected') {
                if ($next eq 'type') {
                    $pending = "$l-spec";
                } elsif ($next eq 'body') {
                    $pending = "$l-body";
                } else {
                    push @found, $tokens[$i + 1] if !@scope || $in_package->();
                    $pending = "$l-spec";
                }
            } elsif ($l eq 'package') {
                $pending = $next eq 'body' ? 'package-body' : 'package';
            } else {
                $pending = 'subprogram';
            }
            @statement = ($t);
            next;
        }
        if ($pending ne '' && $l eq 'is') {
            my $next = lc($tokens[$i + 1] // '');
            if ($next =~ /^(new|separate|abstract|null|<>|\(|\[)$/) {
                $pending = '';
                push @statement, $t;
                next;
            }
            push @scope, [$pending, 0];
            $pending = '';
            @statement = ();
            next;
        }
        if ($l eq 'do' && @statement && lc($statement[0]) eq 'accept') {
            push @scope, ['accept', 1];
            @statement = ();
            next;
        }
        if ($l eq 'record') {
            my $before = lc($tokens[$i - 1] // '');
            if ($before ne 'null' && $before ne 'end') {
                push @scope, ['record', 1];
            }
            push @statement, $t;
            next;
        }
        if ($l eq 'declare') {
            push @scope, ['block', 0];
            @statement = ();
            next;
        }
        if ($l eq 'begin') {
            if (@scope && !$scope[-1][1] && $scope[-1][0] !~ /^package$|-spec$/) {
                $scope[-1][1] = 1;
            } else {
                push @scope, ['block', 1];
            }
            @statement = ();
            next;
        }
        if ($l eq 'end') {
            my $next = lc($tokens[$i + 1] // '');
            if ($next !~ /^(if|loop|case|select|return)$/) {
                pop @scope;
            }
            $i++ while $i < @tokens && $tokens[$i] ne ';';
            @statement = ();
            $pending = '';
            next;
        }
        if ($t eq ';') {
            if ($pending eq '' && $in_package->() && @statement >= 3) {
                my @s = @statement;
                my $colon = 0;
                $colon++ while $colon < @s && $s[$colon] ne ':';
                my $first = lc $s[0];
                if ($colon < @s && $colon > 0
                    && $first !~ /^(type|subtype|use|with|pragma|for|generic|private|limited|overriding|not|procedure|function|entry|package|task|protected|separate)$/
                    && $s[0] =~ /^[A-Za-z]/) {
                    my $after = lc($s[$colon + 1] // '');
                    my $after2 = lc($s[$colon + 2] // '');
                    my $renames = grep { lc($_) eq 'renames' } @s;
                    if ($after ne 'constant' && $after ne 'exception'
                        && !($after eq 'aliased' && $after2 eq 'constant')
                        && !$renames) {
                        for my $k (0 .. $colon - 1) {
                            push @found, $s[$k] if $s[$k] =~ /^[A-Za-z]/;
                        }
                    }
                }
            }
            @statement = ();
            $pending = '';
            next;
        }
        push @statement, $t;
    }
    print STDERR "unbalanced scopes (" . scalar(@scope) . "): $main::current\n" if @scope && $ENV{SO_DEBUG};
    return @found;
}
