with Stabbypossum_Spool_Envelope_Helpers;

--  The lines of an uploaded account list, and the job each of them
--  becomes.  The file comes from a browser and is read before anything
--  else looks at it, so every index into it is proved here.
--
--  A line is Mastodon's CSV: fields separated by commas, never quoted,
--  the account in the first.  The account is "user@host", with or
--  without a leading "@", or the https address of the actor when an
--  export found no name to write.
package Stabbypossum_Account_Import_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Line_Bytes    : constant Positive := 4_096;
   Max_User_Bytes    : constant Positive := 128;
   Max_URL_Bytes     : constant Positive := 2_048;
   Max_Batch_Bytes   : constant Positive := 64;

   function Is_Blank (Ch : Character) return Boolean is
     (Ch = ' ' or else Ch = ASCII.HT or else Ch = ASCII.CR)
     with Global => null;

   --  Value without the blanks around it.
   function Trimmed (Value : String) return String
     with
       Global => null,
       Pre    => Value'Last < Positive'Last,
       Post   => Trimmed'Result'Length <= Value'Length;

   --  The Number-th comma-separated field of Line, trimmed; "" when the
   --  line has fewer fields.
   function Field (Line : String; Number : Positive) return String
     with
       Global => null,
       Pre    => Line'Last < Positive'Last,
       Post   => Field'Result'Length <= Line'Length;

   function Is_User_Character (Ch : Character) return Boolean is
     (Ch in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '.' | '-')
     with Global => null;

   --  Where the name starts: past one leading "@".
   function Name_Start (Value : String) return Integer is
     (if Value'Length > 0 and then Value (Value'First) = '@'
      then Value'First + 1 else Value'First)
     with
       Global => null,
       Pre    => Value'Last < Positive'Last;

   --  Index of the "@" between user and host, or 0.
   function Host_Separator (Value : String) return Natural
     with
       Global => null,
       Pre    => Value'Last < Positive'Last,
       Post   =>
         (if Host_Separator'Result /= 0
          then Host_Separator'Result in Name_Start (Value) .. Value'Last
               and then Value (Host_Separator'Result) = '@');

   function Valid_Handle (Value : String) return Boolean is
     (Value'Length in 3 .. Max_User_Bytes + 254
      and then Value'Last < Positive'Last
      and then Host_Separator (Value) > Name_Start (Value)
      and then Host_Separator (Value) - Name_Start (Value)
               <= Max_User_Bytes
      and then Host_Separator (Value) < Value'Last
      and then (for all I in Name_Start (Value) .. Host_Separator (Value) - 1
                => Is_User_Character (Value (I)))
      and then Stabbypossum_Spool_Envelope_Helpers.Valid_Request_Host
        (Value (Host_Separator (Value) + 1 .. Value'Last)))
     with Global => null;

   function Is_URL_Character (Ch : Character) return Boolean is
     (Ch > ' ' and then Ch < Character'Val (127)
      and then Ch not in '"' | '<' | '>' | '\' | '^' | '`' | '{' | '|'
                       | '}')
     with Global => null;

   function Valid_Actor_URL (Value : String) return Boolean is
     (Value'Length in 9 .. Max_URL_Bytes
      and then Value (Value'First .. Value'First + 7) = "https://"
      and then (for all Ch of Value => Is_URL_Character (Ch)))
     with Global => null;

   function Valid_Account (Value : String) return Boolean is
     (Valid_Handle (Value) or else Valid_Actor_URL (Value))
     with Global => null;

   --  The handle as WebFinger is asked for it: "user@host".
   function Handle (Value : String) return String
     with
       Global => null,
       Pre    => Valid_Handle (Value),
       Post   => Handle'Result'Length in 3 .. Value'Length;

   type Line_Kind is (Blank_Line, Header_Line, Account_Line, Invalid_Line);

   --  Mastodon writes a header on some lists and not on others; the
   --  header is the one line whose first field is this.
   Header_Field : constant String := "Account address";

   function Classify (Line : String) return Line_Kind
     with
       Global => null,
       Pre    => Line'Last < Positive'Last,
       Post   =>
         (if Classify'Result = Account_Line
          then Line'Length <= Max_Line_Bytes
               and then Valid_Account (Field (Line, 1)));

   --  What one imported line asks for.  follow_limited is a follow
   --  whose boosts are not shown.
   function Valid_Operation (Name : String) return Boolean is
     (Name = "follow" or else Name = "follow_limited"
      or else Name = "mute" or else Name = "block")
     with Global => null;

   function Valid_Batch (Name : String) return Boolean is
     (Name'Length in 1 .. Max_Batch_Bytes
      and then (for all Ch of Name => Ch in '0' .. '9' | 'a' .. 'f' | '-'))
     with Global => null;

end Stabbypossum_Account_Import_Helpers;
