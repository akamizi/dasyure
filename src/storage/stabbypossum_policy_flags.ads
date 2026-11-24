--  The flags the administrator added before the five flags
--  (doc/flags-five-levels.md), read only by the start-up migration that
--  puts every row on the nearest of the five, and gone after it.
--
--    flags/<uuid>.json, or flags/<md5 of the name>.json before 1.4.31
--    STILETTO
with Ada.Strings.Unbounded;

with Stabbypossum_Remote_Policy;

package Stabbypossum_Policy_Flags is

   use Ada.Strings.Unbounded;

   type Flag is record
      Id      : Unbounded_String;
      Name    : Unbounded_String;
      Values  : Stabbypossum_Remote_Policy.Limit;
      Created : Natural := 0;
   end record;

   Max_Name_Length : constant := 40;

   --  Base is the instance's folder.
   function Table (Base : String) return String;

   function Valid_Name (Name : String) return Boolean;

   --  The same flag name, ASCII letters in any case.
   function Same_Name (A, B : String) return Boolean;

   --  Text shaped as a UUID: 8-4-4-4-12 lower-case hex digits.
   function Is_Id (Text : String) return Boolean;

   --  The flag whose UUID is Id.
   function Find_Id (Base, Id : String; Item : out Flag) return Boolean;

   --  The flag named Name, ASCII letters in any case.  With Unmoved, a
   --  flag still filed under its name's md5 is found too.
   function Find
     (Base, Name : String; Item : out Flag; Unmoved : Boolean := False)
      return Boolean;

   --  False when the table could not be read completely.
   function Scan
     (Base    : String;
      Process : not null access procedure (Item : Flag)) return Boolean;

end Stabbypossum_Policy_Flags;
