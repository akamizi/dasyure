--  One line of an object's `_n.idx`: which local user holds a
--  notification that embeds that object, and under which identity the
--  notification was published.  A notification is keyed by the activity
--  that caused it, not by the status it shows, so a Delete of the status
--  can only find it through this reference.
--
--  The line is "<uid> <identity>".  A UID never contains a space and an
--  identity is an IRI, so the first space is the separator.
package Stabbypossum_Notification_Ref_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_UID_Bytes      : constant Positive := 128;
   Max_Identity_Bytes : constant Positive := 8_192;

   function Is_Ref_Character (Ch : Character) return Boolean is
     (Ch > ' ' and then Ch /= Character'Val (127))
     with Global => null;

   function Valid_Part (Value : String; Max : Positive) return Boolean is
     (Value'Length in 1 .. Max
      and then (for all Ch of Value => Is_Ref_Character (Ch)))
     with Global => null;

   function Valid_Ref (UID : String; Identity : String) return Boolean is
     (Valid_Part (UID, Max_UID_Bytes)
      and then Valid_Part (Identity, Max_Identity_Bytes))
     with Global => null;

   function Encode (UID : String; Identity : String) return String
     with
       Global => null,
       Pre    => Valid_Ref (UID, Identity),
       Post   => Encode'Result'Length = UID'Length + 1 + Identity'Length;

   --  Index of the separating space, or 0 when Line holds none.
   function Separator (Line : String) return Natural
     with
       Global => null,
       Post   =>
         (if Separator'Result /= 0
          then Separator'Result in Line'Range
               and then Line (Separator'Result) = ' ');

   function Decodes (Line : String) return Boolean is
     (Separator (Line) > Line'First
      and then Separator (Line) < Line'Last
      and then Valid_Part
        (Line (Line'First .. Separator (Line) - 1), Max_UID_Bytes)
      and then Valid_Part
        (Line (Separator (Line) + 1 .. Line'Last), Max_Identity_Bytes))
     with Global => null;

   function Ref_UID (Line : String) return String
     with
       Global => null,
       Pre    => Decodes (Line),
       Post   => Valid_Part (Ref_UID'Result, Max_UID_Bytes);

   function Ref_Identity (Line : String) return String
     with
       Global => null,
       Pre    => Decodes (Line),
       Post   => Valid_Part (Ref_Identity'Result, Max_Identity_Bytes);

end Stabbypossum_Notification_Ref_Helpers;
