package body Stabbypossum_Mastoapi_Classification_Helpers
  with SPARK_Mode
is

   function ASCII_Lower (Ch : Character) return Character
     with Global => null
   is
   begin
      if Ch in 'A' .. 'Z' then
         return Character'Val
           (Character'Pos (Ch) - Character'Pos ('A') + Character'Pos ('a'));
      end if;

      return Ch;
   end ASCII_Lower;

   function Lower (Value : String) return String
     with
       Global => null,
       Post => Lower'Result'Length = Value'Length
   is
      Result : String (Value'Range);
   begin
      for I in Value'Range loop
         Result (I) := ASCII_Lower (Value (I));
      end loop;

      return Result;
   end Lower;

   function Is_Remote_Status_Type (Kind : String) return Boolean is
   begin
      return Kind = "Note"
        or else Kind = "Article"
        or else Kind = "Question"
        or else Kind = "Page";
   end Is_Remote_Status_Type;

   function Is_Timeline_Status_Type (Kind : String) return Boolean is
   begin
      return Kind = "Note"
        or else Kind = "Question"
        or else Kind = "Page"
        or else Kind = "Article"
        or else Kind = "Video"
        or else Kind = "Audio"
        or else Kind = "Event";
   end Is_Timeline_Status_Type;

   function Masto_Date_Has_Enough_Length (Value : String) return Boolean is
   begin
      return Value'Length >= 19;
   end Masto_Date_Has_Enough_Length;

   function Masto_Date_From_ISO (Value : String) return String is
   begin
      return Value (Value'First .. Value'First + 18) & ".000Z";
   end Masto_Date_From_ISO;

   function Masto_ID_MD5 (Value : String) return String is
   begin
      if Value'Length >= 32 then
         return Lower (Value (Value'Last - 31 .. Value'Last));
      end if;

      return Lower (Value);
   end Masto_ID_MD5;

end Stabbypossum_Mastoapi_Classification_Helpers;
