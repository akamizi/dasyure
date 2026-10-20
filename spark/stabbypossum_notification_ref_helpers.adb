package body Stabbypossum_Notification_Ref_Helpers
  with SPARK_Mode
is

   function Encode (UID : String; Identity : String) return String is
      Result : String (1 .. UID'Length + 1 + Identity'Length) :=
        [others => ' '];
   begin
      Result (1 .. UID'Length) := UID;
      Result (UID'Length + 1) := ' ';
      Result (UID'Length + 2 .. Result'Last) := Identity;
      return Result;
   end Encode;

   function Separator (Line : String) return Natural is
   begin
      for I in Line'Range loop
         if Line (I) = ' ' then
            return I;
         end if;
      end loop;
      return 0;
   end Separator;

   function Ref_UID (Line : String) return String is
     (Line (Line'First .. Separator (Line) - 1));

   function Ref_Identity (Line : String) return String is
     (Line (Separator (Line) + 1 .. Line'Last));

end Stabbypossum_Notification_Ref_Helpers;
