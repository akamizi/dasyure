package body Stabbypossum_Path_Safety_Helpers
  with SPARK_Mode
is

   function Is_Safe_Static_Name (Name : String) return Boolean is
   begin
      if Name'Length = 0 then
         return False;
      end if;

      for I in Name'Range loop
         if Name (I) = '/' then
            return False;
         end if;

         pragma Loop_Invariant
           (for all Seen in Name'First .. I => Name (Seen) /= '/');
      end loop;

      if Name'Length >= 2 then
         for I in Name'First .. Name'Last - 1 loop
            if Name (I) = '.' and then Name (I + 1) = '.' then
               return False;
            end if;
         end loop;
      end if;

      return True;
   end Is_Safe_Static_Name;

   function Is_Safe_Path_Component (Name : String) return Boolean is
   begin
      if Name'Length = 0
        or else Name'Length > 255
        or else Name = "."
        or else Name = ".."
      then
         return False;
      end if;

      for Index in Name'Range loop
         if Name (Index) = '/'
           or else Name (Index) = '\'
           or else Name (Index) = ASCII.NUL
         then
            return False;
         end if;

         pragma Loop_Invariant
           (for all Seen in Name'First .. Index =>
              Name (Seen) /= '/'
              and then Name (Seen) /= '\'
              and then Name (Seen) /= ASCII.NUL);
      end loop;

      return True;
   end Is_Safe_Path_Component;

   function Contains_Unsafe_Path (Value : String) return Boolean is
   begin
      for I in Value'Range loop
         if Value (I) = '\' then
            return True;
         end if;
      end loop;

      if Value'Length >= 2 then
         for I in Value'First .. Value'Last - 1 loop
            if (Value (I) = '.' and then Value (I + 1) = '.')
              or else (Value (I) = '/' and then Value (I + 1) = '/')
            then
               return True;
            end if;
         end loop;
      end if;

      return False;
   end Contains_Unsafe_Path;

end Stabbypossum_Path_Safety_Helpers;
