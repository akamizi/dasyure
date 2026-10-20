#!/usr/bin/env perl
use strict;
use warnings;

# Conservative pass: only receivers declared as facade Value in this file.
# Ambiguous operands/array overloads are left for compiler-guided conversion.
for my $path (@ARGV) {
    open my $input, '<', $path or die "$path: $!";
    local $/;
    my $original = <$input>;
    close $input;
    my @literals;
    my $source = $original;
    $source =~ s{(--[^\n]*|'[^\n]'|"(?:[^"]|"")*")}{push(@literals,$1); "ZZLITERAL".$#literals."ZZ"}ge;
    my %values;
    while ($source =~ /\b([A-Za-z]\w*(?:\s*,\s*[A-Za-z]\w*)*)\s*:\s*(?:(?:constant|in\s+out|in|out)\s+)?Stabbypossum_JSON\.Value\b/g) {
        $values{$_} = 1 for split /\s*,\s*/, $1;
    }
    my $changes = 0;
    my %mutated;
    for my $name (sort keys %values) {
        $changes += $source =~ s/(?<![\w.])\Q$name\E\.Kind\b/Stabbypossum_JSON.Kind ($name)/g;
        $changes += $source =~ s/(?<![\w.])\Q$name\E\.Has_Field\s*\(([^()]*)\)/Stabbypossum_JSON.Has_Field ($name, $1)/g;
        $changes += $source =~ s/(?<![\w.])\Q$name\E\.Map_JSON_Object\s*\(([^()]*)\)/Stabbypossum_JSON.Iterate ($name, $1)/g;
        $changes += $source =~ s/(?<![\w.])\Q$name\E\.Get_Long_Float\s*\(/Stabbypossum_JSON.Get_Long_Float ($name, /g;
        $changes += $source =~ s/(?<![\w.])\Q$name\E\.Get_Long_Float\b(?!\s*\()/Stabbypossum_JSON.Get_Long_Float ($name)/g;
        $changes += $source =~ s/(?<![\w.])\Q$name\E\.Get\s*\(/Stabbypossum_JSON.Get ($name, /g;
        $changes += $source =~ s/(?<![\w.])\Q$name\E\.Get\b(?!\s*\()/Stabbypossum_JSON.Get ($name)/g;
        # All operands are resolved by the central overload set. Parameter
        # modes and parent-child writeback still require compiler/manual review.
        my $n = $source =~ s/(?<![\w.])\Q$name\E\.Set_Field\s*\(/Stabbypossum_JSON.Set_Field ($name, /g;
        $changes += $n;
        $mutated{$name} = 1 if $n;
    }
    for my $name (keys %mutated) {
        $source =~ s/(\b\Q$name\E\s*:\s*)constant\s+(Stabbypossum_JSON\.Value\b)/$1$2/g;
    }
    # Already converted field expressions retain their JSON type. This also
    # handles nested calls without guessing the type of an unrelated .Kind.
    for (1 .. 8) {
        my $n = 0;
        $n += $source =~ s{(?<![\w.])((?:Stabbypossum_JSON\.)?(?:Field|Get)\s*(\((?:[^()]++|(?2))*\)))\.Get\s*\(}{Stabbypossum_JSON.Get ($1, }g;
        $n += $source =~ s{(?<![\w.])((?:Stabbypossum_JSON\.)?(?:Field|Get)\s*(\((?:[^()]++|(?2))*\)))\.Get\b(?!\s*\()}{Stabbypossum_JSON.Get ($1)}g;
        $n += $source =~ s{(?<![\w.])((?:Stabbypossum_JSON\.)?(?:Field|Get)\s*(\((?:[^()]++|(?2))*\)))\.Kind\b}{Stabbypossum_JSON.Kind ($1)}g;
        $changes += $n;
        last unless $n;
    }
    $source =~ s/ZZLITERAL(\d+)ZZ/$literals[$1]/ge;
    next if $source eq $original;
    open my $output, '>', $path or die "$path: $!";
    print {$output} $source;
    close $output or die "$path: $!";
    print "$path: $changes operation substitutions\n";
}
