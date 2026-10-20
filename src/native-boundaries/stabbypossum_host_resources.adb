with Ada.Strings.Fixed;
with Ada.Text_IO;
with Interfaces.C;
with Interfaces.C.Strings;

package body Stabbypossum_Host_Resources is
   use type Interfaces.C.int;

   function C_Disk_Space
     (Path        : Interfaces.C.Strings.chars_ptr;
      Free_Bytes  : access Interfaces.C.unsigned_long_long;
      Total_Bytes : access Interfaces.C.unsigned_long_long)
      return Interfaces.C.int
     with Import, Convention => C, External_Name => "xeno_disk_space";

   function Disk (Path : String) return Disk_Space is
      C_Path : Interfaces.C.Strings.chars_ptr :=
        Interfaces.C.Strings.New_String (Path);
      Free   : aliased Interfaces.C.unsigned_long_long := 0;
      Total  : aliased Interfaces.C.unsigned_long_long := 0;
      Code   : constant Interfaces.C.int :=
        C_Disk_Space (C_Path, Free'Access, Total'Access);
   begin
      Interfaces.C.Strings.Free (C_Path);
      if Code /= 0 then
         return (others => <>);
      end if;
      return (Known       => True,
              Free_Bytes  => Long_Long_Integer (Free),
              Total_Bytes => Long_Long_Integer (Total));
   exception
      when others =>
         return (others => <>);
   end Disk;

   function Resident_Bytes return Long_Long_Integer is
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, "/proc/self/status");
      while not Ada.Text_IO.End_Of_File (File) loop
         declare
            Line : constant String := Ada.Text_IO.Get_Line (File);
         begin
            --  "VmRSS:     12345 kB"
            if Line'Length > 6
              and then Line (Line'First .. Line'First + 5) = "VmRSS:"
            then
               Ada.Text_IO.Close (File);
               declare
                  Rest : constant String :=
                    Ada.Strings.Fixed.Trim
                      (Line (Line'First + 6 .. Line'Last), Ada.Strings.Both);
                  Space : constant Natural :=
                    Ada.Strings.Fixed.Index (Rest, " ");
               begin
                  return 1024 * Long_Long_Integer'Value
                    (if Space = 0 then Rest
                     else Rest (Rest'First .. Space - 1));
               end;
            end if;
         end;
      end loop;
      Ada.Text_IO.Close (File);
      return 0;
   exception
      when others =>
         if Ada.Text_IO.Is_Open (File) then
            Ada.Text_IO.Close (File);
         end if;
         return 0;
   end Resident_Bytes;

end Stabbypossum_Host_Resources;
