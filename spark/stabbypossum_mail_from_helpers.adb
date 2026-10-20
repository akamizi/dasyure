package body Stabbypossum_Mail_From_Helpers
  with SPARK_Mode
is

   function Is_Bare_Safe (Name : String) return Boolean is
   begin
      if Name'Length = 0 then
         return False;
      end if;
      for Index in Name'Range loop
         if Name (Index) not in
           'A' .. 'Z' | 'a' .. 'z' | '0' .. '9'
           | '!' | '#' | '$' | '%' | '&' | ''' | '*' | '+' | '-' | '/'
           | '=' | '?' | '^' | '_' | '`' | '{' | '|' | '}' | '~' | ' '
         then
            return False;
         end if;
      end loop;
      --  A name may not begin or end with the space that is allowed
      --  between its words.
      return Name (Name'First) /= ' ' and then Name (Name'Last) /= ' ';
   end Is_Bare_Safe;

   function Quoted_Display (Name : String) return String is
      Out_Text : String (1 .. 2 * Name'Length + 2);
      Last     : Natural := 0;

      procedure Put (C : Character)
        with Pre => Last < Out_Text'Last, Post => Last = Last'Old + 1
      is
      begin
         Last := Last + 1;
         Out_Text (Last) := C;
      end Put;
   begin
      if Name'Length = 0 then
         return "";
      end if;
      if Is_Bare_Safe (Name) then
         return Name;
      end if;
      Put ('"');
      for Index in Name'Range loop
         if Name (Index) = '"' or else Name (Index) = '\' then
            Put ('\');
         end if;
         Put (Name (Index));
      end loop;
      Put ('"');
      return Out_Text (1 .. Last);
   end Quoted_Display;

   function Header_Length_Bound
     (Name : String; Mailbox : String; Domain : String) return Natural is
   begin
      return 2 * Name'Length + 2 + 1 + Mailbox'Length + 1 + Domain'Length + 2;
   end Header_Length_Bound;

end Stabbypossum_Mail_From_Helpers;
