#!/usr/bin/env perl
use strict;
use warnings;

# Mechanical migration only. No compatibility methods are injected into the
# application. Remaining operations must be converted with type/ownership review.
my %replace = (
    JSON_Value => 'Value', JSON_Array => 'Value',
    JSON_Value_Type => 'Value_Kind', JSON_Null => 'Create_Null',
    JSON_Object_Type => 'Object_Value', JSON_Array_Type => 'Array_Value',
    JSON_String_Type => 'String_Value', JSON_Int_Type => 'Integer_Value',
    JSON_Float_Type => 'Real_Value', JSON_Boolean_Type => 'Boolean_Value',
    JSON_Null_Type => 'Null_Value', Empty_Array => 'Create_Array',
);
my $tokens = join '|', sort { length($b) <=> length($a) } keys %replace;
for my $path (@ARGV) {
    open my $input, '<', $path or die "$path: $!";
    local $/;
    my $source = <$input>;
    close $input;
    # Operate on code only: preserve Ada comments and quoted string literals.
    my @parts = split /(--[^\n]*|'[^\n]'|"(?:[^"]|"")*")/, $source;
    my $changed = 0;
    for my $part (@parts) {
        next if $part =~ /^(?:--|"|')/;
        $changed += $part =~ s/(?<![\w.])(?:GNATCOLL\.JSON\.)?($tokens)\b/'Stabbypossum_JSON.' . $replace{$1}/ge;
        $changed += $part =~ s/\bGNATCOLL\.JSON\b/Stabbypossum_JSON/g;
    }
    next unless $changed;
    my $result = join '', @parts;
    if ($result !~ /^\s*with\s+Stabbypossum_JSON\s*;/m) {
        $result = "with Stabbypossum_JSON;\n" . $result;
    }
    open my $output, '>', $path or die "$path: $!";
    print {$output} $result;
    close $output or die "$path: $!";
    print "$path: $changed substitutions\n";
}
