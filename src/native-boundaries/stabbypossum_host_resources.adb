with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Ada.Text_IO;
with Interfaces.C;
with Interfaces.C.Strings;
with Stabbypossum_Log;

package body Stabbypossum_Host_Resources is
   use type Interfaces.C.int;
   use type Interfaces.C.Strings.chars_ptr;

   --  The Stats page shows unknown or 0 for these; the reason is here.
   procedure Unknown (Event, Reason, Site, Extra : String) is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "host-resources", Event => Event, Reason => Reason,
         File => "src/native-boundaries/stabbypossum_host_resources.adb",
         Line => 1, Site => Site, Extra => Extra);
   end Unknown;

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
      Code   : Interfaces.C.int;
   begin
      Code := C_Disk_Space (C_Path, Free'Access, Total'Access);
      Interfaces.C.Strings.Free (C_Path);
      if Code /= 0 then
         Unknown ("disk-unknown", "statvfs-failed",
                  "xulf-e91b7cb1-1ac6-4c30-b5a2-7e4b50b95e0a",
                  Stabbypossum_Log.Field ("path", Path)
                  & Stabbypossum_Log.Field ("code", Integer (Code)));
         return (others => <>);
      end if;
      return (Known       => True,
              Free_Bytes  => Long_Long_Integer (Free),
              Total_Bytes => Long_Long_Integer (Total));
   exception
      when Error : others =>
         if C_Path /= Interfaces.C.Strings.Null_Ptr then
            Interfaces.C.Strings.Free (C_Path);
         end if;
         Unknown ("disk-unknown", "exception",
                  "xulf-e91b7cb1-1ac6-4c30-b5a2-7e4b50b95e0a",
                  Stabbypossum_Log.Field ("path", Path)
                  & Stabbypossum_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error)));
         return (others => <>);
   end Disk;

   --  One "Name:<TAB>   12345 kB" line of /proc/self/status, in bytes;
   --  0 when unknown, said at ERROR at Missing_Site or Unreadable_Site.
   function Status_Bytes
     (Name, Missing_Reason, Missing_Site, Unreadable_Site : String)
      return Long_Long_Integer
   is
      Blanks : constant Ada.Strings.Maps.Character_Set :=
        Ada.Strings.Maps.To_Set (' ' & ASCII.HT);
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, "/proc/self/status");
      while not Ada.Text_IO.End_Of_File (File) loop
         declare
            Line : constant String := Ada.Text_IO.Get_Line (File);
         begin
            --  The kernel puts a tab after the colon, which a plain Trim
            --  leaves.
            if Line'Length > Name'Length
              and then Line (Line'First .. Line'First + Name'Length - 1)
                = Name
            then
               Ada.Text_IO.Close (File);
               declare
                  Rest : constant String :=
                    Ada.Strings.Fixed.Trim
                      (Line (Line'First + Name'Length .. Line'Last),
                       Left  => Blanks,
                       Right => Blanks);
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
      Unknown ("memory-unknown", Missing_Reason, Missing_Site, "");
      return 0;
   exception
      when Error : others =>
         if Ada.Text_IO.Is_Open (File) then
            Ada.Text_IO.Close (File);
         end if;
         Unknown ("memory-unknown", "proc-status-unreadable",
                  Unreadable_Site,
                  Stabbypossum_Log.Field ("proc-line", Name)
                  & Stabbypossum_Log.Field
                    ("exception", Ada.Exceptions.Exception_Name (Error)));
         return 0;
   end Status_Bytes;

   function Resident_Bytes return Long_Long_Integer is
     (Status_Bytes ("VmRSS:", "no-vmrss-line",
                    "xulf-06739114-9010-45a2-93ec-06ea6be4fa7f",
                    "xulf-1d8f465f-b632-4eed-a5a5-6fb2c99195f9"));

   function Anonymous_Bytes return Long_Long_Integer is
     (Status_Bytes ("RssAnon:", "no-rssanon-line",
                    "xulf-2b0fdf76-ca67-4f67-a8a5-a6643319ab54",
                    "xulf-e0bb44dc-7f54-499e-a726-6f5581fa609c"));

   function Arenas_Limited return Boolean is
      function C_Arena_Limit return Interfaces.C.int
        with Import, Convention => C, External_Name => "xeno_arena_limit";
   begin
      --  -1: not glibc, whose allocator has no such arenas to limit.
      return C_Arena_Limit /= 1;
   end Arenas_Limited;

   function Heap_In_Use return Long_Long_Integer is
      function C_Heap_In_Use
        (In_Use : access Interfaces.C.unsigned_long_long)
         return Interfaces.C.int
        with Import, Convention => C, External_Name => "xeno_heap_in_use";
      In_Use : aliased Interfaces.C.unsigned_long_long := 0;
   begin
      --  1: not glibc 2.33 or later, which has no mallinfo2 to ask.
      if C_Heap_In_Use (In_Use'Access) /= 0 then
         return -1;
      end if;
      return Long_Long_Integer (In_Use);
   end Heap_In_Use;

   procedure Return_Free_Memory is
      procedure C_Heap_Trim
        with Import, Convention => C, External_Name => "xeno_heap_trim";
   begin
      C_Heap_Trim;
   end Return_Free_Memory;

end Stabbypossum_Host_Resources;
