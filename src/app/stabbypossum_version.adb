with Ada.Environment_Variables;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

package body Stabbypossum_Version is
   use Ada.Strings.Unbounded;

   function Safe_Build (Value : String) return String is
      Max_Length : constant Natural := 64;
      Result     : Unbounded_String;
      Count      : Natural := 0;
   begin
      for Ch of Value loop
         exit when Count >= Max_Length;

         if (Ch >= 'a' and then Ch <= 'z')
           or else (Ch >= 'A' and then Ch <= 'Z')
           or else (Ch >= '0' and then Ch <= '9')
           or else Ch = '.'
           or else Ch = '_'
           or else Ch = '-'
           or else Ch = '+'
         then
            Append (Result, Ch);
         else
            Append (Result, '_');
         end if;

         Count := Count + 1;
      end loop;

      return Ada.Strings.Fixed.Trim (To_String (Result), Ada.Strings.Both);
   end Safe_Build;

   function Env (Name : String) return String is
   begin
      if Ada.Environment_Variables.Exists (Name) then
         return Safe_Build (Ada.Environment_Variables.Value (Name));
      end if;

      return "";
   exception
      when others =>
         return "";
   end Env;

   function Build return String is
      Explicit : constant String := Env ("STABBYPOSSUM_BUILD");
      Drone_SHA : constant String := Env ("DRONE_COMMIT_SHA");
   begin
      if Explicit /= "" then
         return Explicit;
      elsif Drone_SHA /= "" then
         return Drone_SHA;
      else
         return "local";
      end if;
   end Build;

   function Runtime_Product_Token return String is
   begin
      return Product_Token & "." & Build;
   end Runtime_Product_Token;
end Stabbypossum_Version;
