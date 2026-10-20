package body Stabbypossum_Session_Helpers
  with SPARK_Mode
is

   function Max_Age_Image (Max_Age_Seconds : Long_Long_Integer) return String
     with
       Global => null,
       Post =>
         Max_Age_Image'Result'First = 1
         and then Max_Age_Image'Result'Length <= 20
   is
      Raw : constant String :=
        Long_Long_Integer'Image (Max_Age_Seconds);
   begin
      if Raw'Length > 0 and then Raw (Raw'First) = ' ' then
         declare
            Trimmed : constant String (1 .. Raw'Length - 1) :=
              Raw (Raw'First + 1 .. Raw'Last);
         begin
            return Trimmed;
         end;
      end if;

      declare
         Copy : constant String (1 .. Raw'Length) := Raw;
      begin
         return Copy;
      end;
   end Max_Age_Image;

   function Session_Expired
     (Created_Unix_Seconds : Long_Long_Integer;
      Now_Unix_Seconds     : Long_Long_Integer) return Boolean
   is
   begin
      if Now_Unix_Seconds < Created_Unix_Seconds then
         return True;
      end if;

      return Now_Unix_Seconds - Created_Unix_Seconds
        > Max_Session_Age_Seconds;
   end Session_Expired;

   function Set_Cookie_Header
     (Cookie_Name    : String;
      Token          : String;
      Secure         : Boolean;
      Max_Age_Seconds : Long_Long_Integer := Max_Session_Age_Seconds)
      return String
   is
   begin
      return
        Cookie_Name & "=" & Token
        & "; Max-Age=" & Max_Age_Image (Max_Age_Seconds)
        & "; HttpOnly; Path=/; SameSite=Lax"
        & (if Secure then "; Secure" else "");
   end Set_Cookie_Header;

   function Clear_Cookie_Header
     (Cookie_Name : String;
      Secure      : Boolean) return String
   is
   begin
      return
        Cookie_Name & "=; Max-Age=0; HttpOnly; Path=/; SameSite=Lax"
        & (if Secure then "; Secure" else "");
   end Clear_Cookie_Header;

end Stabbypossum_Session_Helpers;
