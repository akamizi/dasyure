with Ada.Calendar.Formatting;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Interfaces.C;

with GNAT.OS_Lib;

with Stabbypossum_Host_Resources;
with Stabbypossum_Log;

package body Stabbypossum_Memory_Samples is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;
   use type GNAT.OS_Lib.File_Descriptor;
   use type Interfaces.C.int;

   Source : constant String := "src/app/stabbypossum_memory_samples.adb";

   --  A file twice as long as the ring is written again whole.
   Rewrite_At : constant := 2 * Capacity;

   --  What Load reads at most: the file's end, if it ever grew past it.
   Read_Limit : constant := 256 * 1024;

   Epoch : constant Ada.Calendar.Time :=
     Ada.Calendar.Formatting.Time_Of (1970, 1, 1, 0.0, Time_Zone => 0);

   function C_Fsync (FD : Interfaces.C.int) return Interfaces.C.int
     with Import, Convention => C, External_Name => "fsync";

   function Unix_Seconds (T : Ada.Calendar.Time) return Long_Long_Integer is
     (Long_Long_Integer (Duration'(T - Epoch)));

   function Path (Base : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (Base, "stats"), "memory.txt"));

   protected Ring is
      procedure Put (Item : Sample);
      procedure Set (From : Snapshot);
      function Get return Snapshot;
   private
      Items : Sample_Array;
      First : Positive := 1;    --  the oldest
      Count : Natural := 0;
   end Ring;

   protected body Ring is
      procedure Put (Item : Sample) is
      begin
         if Count < Capacity then
            Count := Count + 1;
            Items ((First + Count - 2) mod Capacity + 1) := Item;
         else
            Items (First) := Item;
            First := First mod Capacity + 1;
         end if;
      end Put;

      procedure Set (From : Snapshot) is
      begin
         Items := From.Items;
         First := 1;
         Count := From.Count;
      end Set;

      function Get return Snapshot is
         Result : Snapshot;
      begin
         Result.Count := Count;
         for N in 1 .. Count loop
            Result.Items (N) := Items ((First + N - 2) mod Capacity + 1);
         end loop;
         return Result;
      end Get;
   end Ring;

   function Recent return Snapshot is (Ring.Get);

   function Big (N : Long_Long_Integer) return String is
     (Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (N), Ada.Strings.Left));

   function Image (Item : Sample) return String is
     (Big (Item.At_Time) & ASCII.HT & Big (Item.Heap) & ASCII.HT
      & Big (Item.Resident) & ASCII.HT & Big (Item.Anonymous) & ASCII.HT
      & (if Item.Started then "start" else "-") & ASCII.LF);

   function Parse
     (Text : String;
      Now  : Ada.Calendar.Time;
      Bad  : out Natural) return Snapshot
   is
      Oldest : constant Long_Long_Integer :=
        Unix_Seconds (Now) - Long_Long_Integer (Keep);
      Result : Snapshot;
      First  : Positive := Text'First;

      procedure Line (Item : String) is
         Fields : array (1 .. 5) of Natural := [others => 0];
         Start  : Positive := Item'First;
         Value  : Sample;
      begin
         --  Fields (K): the index of the tab ending field K.
         for K in 1 .. 4 loop
            Fields (K) := Ada.Strings.Fixed.Index (Item (Start .. Item'Last),
                                                   [ASCII.HT]);
            if Fields (K) = 0 then
               Bad := Bad + 1;
               return;
            end if;
            Start := Fields (K) + 1;
         end loop;
         Value :=
           (At_Time   => Long_Long_Integer'Value
              (Item (Item'First .. Fields (1) - 1)),
            Heap      => Long_Long_Integer'Value
              (Item (Fields (1) + 1 .. Fields (2) - 1)),
            Resident  => Long_Long_Integer'Value
              (Item (Fields (2) + 1 .. Fields (3) - 1)),
            Anonymous => Long_Long_Integer'Value
              (Item (Fields (3) + 1 .. Fields (4) - 1)),
            Started   => Item (Fields (4) + 1 .. Item'Last) = "start");
         if not Value.Started and then Item (Fields (4) + 1 .. Item'Last) /= "-"
         then
            Bad := Bad + 1;
         elsif Value.At_Time >= Oldest then
            if Result.Count = Capacity then
               Result.Items (1 .. Capacity - 1) := Result.Items (2 .. Capacity);
            else
               Result.Count := Result.Count + 1;
            end if;
            Result.Items (Result.Count) := Value;
         end if;
      exception
         when Constraint_Error =>
            Bad := Bad + 1;
      end Line;
   begin
      Bad := 0;
      for Index in Text'Range loop
         if Text (Index) = ASCII.LF then
            if Index > First then
               Line (Text (First .. Index - 1));
            end if;
            First := Index + 1;
         end if;
      end loop;
      --  What follows the last line feed is a line a crash cut short.
      if First <= Text'Last then
         Bad := Bad + 1;
      end if;
      return Result;
   end Parse;

   procedure Say_Error (Event, Reason, Site, File : String; Extra : String := "")
   is
   begin
      Stabbypossum_Log.Error_XULF
        (Context => "stats.memory",
         Event   => Event,
         Reason  => Reason,
         File    => Source,
         Line    => 1,
         Site    => Site,
         Extra   => Stabbypossum_Log.Field ("path", File) & Extra
           & Stabbypossum_Log.Field ("retry", "next-sample"),
         Required_Fields => "path,retry");
   end Say_Error;

   --  The whole of Text written to FD and fsynced.
   function Put_Synced
     (FD : GNAT.OS_Lib.File_Descriptor; Text : String) return Boolean is
   begin
      return (Text'Length = 0
              or else GNAT.OS_Lib.Write (FD, Text'Address, Text'Length)
                = Text'Length)
        and then C_Fsync (Interfaces.C.int (FD)) = 0;
   end Put_Synced;

   --  The file replaced by Text: written beside it, fsynced, renamed over
   --  it, and the directory fsynced.
   function Replace (File, Text : String) return Boolean is
      Temp : constant String := File & ".tmp";
      Dir  : constant String := Ada.Directories.Containing_Directory (File);
      FD   : GNAT.OS_Lib.File_Descriptor;
      Done : Boolean;
   begin
      Ada.Directories.Create_Path (Dir);
      FD := GNAT.OS_Lib.Create_File (Temp, GNAT.OS_Lib.Binary);
      if FD = GNAT.OS_Lib.Invalid_FD then
         Say_Error ("write-failed", "create-failed",
                    "xulf-e937f65c-43dc-47f7-9684-c1c619120e9f", Temp);
         return False;
      end if;
      Done := Put_Synced (FD, Text);
      GNAT.OS_Lib.Close (FD);
      if not Done then
         Say_Error ("write-failed", "write-or-fsync",
                    "xulf-0526c553-95a1-4e80-b217-53f13a7dc722", Temp);
         return False;
      end if;
      GNAT.OS_Lib.Rename_File (Temp, File, Done);
      if not Done then
         Say_Error ("write-failed", "rename-failed",
                    "xulf-009320ae-5d65-4df0-9248-16f8758d7b5a", File);
         return False;
      end if;
      FD := GNAT.OS_Lib.Open_Read (Dir, GNAT.OS_Lib.Binary);
      Done := FD /= GNAT.OS_Lib.Invalid_FD
        and then C_Fsync (Interfaces.C.int (FD)) = 0;
      if FD /= GNAT.OS_Lib.Invalid_FD then
         GNAT.OS_Lib.Close (FD);
      end if;
      if not Done then
         Say_Error ("write-failed", "directory-fsync-failed",
                    "xulf-ef9eec7c-9148-427f-8df1-b302c989fa99", Dir);
      end if;
      return Done;
   end Replace;

   procedure Write_Whole (Into : in out Writer) is
      Items : constant Snapshot := Ring.Get;
      Text  : Unbounded_String;
   begin
      for N in 1 .. Items.Count loop
         Append (Text, Image (Items.Items (N)));
      end loop;
      if Replace (Path (To_String (Into.Base)), To_String (Text)) then
         Into.Whole := False;
         Into.Lines := Items.Count;
      end if;
   end Write_Whole;

   --  The end of the file, Read_Limit bytes at most, from a line's start.
   function Read_File (File : String) return String is
      FD : GNAT.OS_Lib.File_Descriptor;
   begin
      if not Ada.Directories.Exists (File) then
         return "";
      end if;
      FD := GNAT.OS_Lib.Open_Read (File, GNAT.OS_Lib.Binary);
      if FD = GNAT.OS_Lib.Invalid_FD then
         Say_Error ("read-failed", "open-failed",
                    "xulf-6a92a87d-d0ab-4685-b9ee-888723ae0a30", File);
         return "";
      end if;
      declare
         Size : constant Long_Integer := GNAT.OS_Lib.File_Length (FD);
         Want : constant Natural :=
           Natural (Long_Integer'Min (Size, Read_Limit));
         Text : String (1 .. Want);
         Got  : Integer;
      begin
         if Size > Read_Limit then
            GNAT.OS_Lib.Lseek (FD, Size - Read_Limit, GNAT.OS_Lib.Seek_Set);
         end if;
         Got := (if Want = 0 then 0
                 else GNAT.OS_Lib.Read (FD, Text'Address, Want));
         GNAT.OS_Lib.Close (FD);
         if Got < 0 then
            Say_Error ("read-failed", "read-failed",
                       "xulf-2bee633b-12c8-49e6-af6b-0e819e7ffa73", File);
            return "";
         end if;
         if Size > Read_Limit then
            --  Started inside a line: from the next one.
            return Text (Ada.Strings.Fixed.Index (Text (1 .. Got), [ASCII.LF])
                         + 1 .. Got);
         end if;
         return Text (1 .. Got);
      end;
   end Read_File;

   procedure Load
     (Into : in out Writer;
      Base : String;
      Now  : Ada.Calendar.Time := Ada.Calendar.Clock)
   is
      File : constant String := Path (Base);
      Bad  : Natural := 0;
   begin
      Into.Base := To_Unbounded_String (Base);
      Into.Whole := True;
      Into.Lines := 0;
      declare
         Back : constant Snapshot := Parse (Read_File (File), Now, Bad);
      begin
         Ring.Set (Back);
         if Bad > 0 then
            --  A crash cuts the last line: expected, said once.
            Stabbypossum_Log.Warn_XULF
              (Context => "stats.memory",
               Event   => "lines-dropped",
               Reason  => "damaged-or-cut",
               File    => Source,
               Line    => 1,
               Site    => "xulf-db1ba2dd-9817-460c-a410-92720e0bf39a",
               Extra   => Stabbypossum_Log.Field ("path", File)
                 & Stabbypossum_Log.Field ("lines", Bad)
                 & Stabbypossum_Log.Field ("kept", Back.Count),
               Required_Fields => "path,lines,kept");
         end if;
      end;
      Write_Whole (Into);
   exception
      when Error : others =>
         Into.Whole := True;
         Say_Error ("load-failed", "exception",
                    "xulf-0ff99b38-5984-4866-ab50-a4e52e448935", File,
                    Stabbypossum_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error)));
   end Load;

   procedure Add (Into : in out Writer; Item : Sample) is
      File : constant String := Path (To_String (Into.Base));
   begin
      Ring.Put (Item);
      if Length (Into.Base) = 0 then
         return;
      end if;
      if Into.Whole or else Into.Lines >= Rewrite_At then
         Into.Whole := True;
         Write_Whole (Into);
         return;
      end if;
      declare
         --  Made before the file is opened: if it raises, no descriptor
         --  is left open.
         Line : constant String := Image (Item);
         FD : constant GNAT.OS_Lib.File_Descriptor :=
           GNAT.OS_Lib.Open_Append (File, GNAT.OS_Lib.Binary);
         Done : Boolean;
      begin
         if FD = GNAT.OS_Lib.Invalid_FD then
            Into.Whole := True;
            Say_Error ("write-failed", "open-failed",
                       "xulf-f86b7469-ce7f-4f31-8bcf-afa98641ee8c", File);
            return;
         end if;
         Done := Put_Synced (FD, Line);
         GNAT.OS_Lib.Close (FD);
         if Done then
            Into.Lines := Into.Lines + 1;
         else
            --  The file may end inside a line now: the next write
            --  replaces it with the ring.
            Into.Whole := True;
            Say_Error ("write-failed", "write-or-fsync",
                       "xulf-e91da9bf-6ddd-4cc1-a3af-7e69c818a78a", File);
         end if;
      end;
   exception
      when Error : others =>
         Into.Whole := True;
         Say_Error ("write-failed", "exception",
                    "xulf-f463d591-c460-46e4-9ce3-5b2e7ff743ba", File,
                    Stabbypossum_Log.Field
                      ("exception", Ada.Exceptions.Exception_Name (Error)));
   end Add;

   function Measure
     (Started : Boolean;
      Now     : Ada.Calendar.Time := Ada.Calendar.Clock) return Sample
   is
      Resident  : constant Long_Long_Integer :=
        Stabbypossum_Host_Resources.Resident_Bytes;
      Anonymous : constant Long_Long_Integer :=
        Stabbypossum_Host_Resources.Anonymous_Bytes;
   begin
      return
        (At_Time   => Unix_Seconds (Now),
         Heap      => Stabbypossum_Host_Resources.Heap_In_Use,
         Resident  => (if Resident > 0 then Resident else -1),
         Anonymous => (if Anonymous > 0 then Anonymous else -1),
         Started   => Started);
   end Measure;

end Stabbypossum_Memory_Samples;
