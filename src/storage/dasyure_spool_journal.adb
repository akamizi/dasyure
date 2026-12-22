with Ada.Containers.Ordered_Sets;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Interfaces.C;
with Interfaces.C.Strings;
with System;

with GNAT.OS_Lib;

with Dasyure_Fault_Hang;
with Dasyure_Log;
with Dasyure_Spool_Gauges;

package body Dasyure_Spool_Journal is
   use Ada.Strings.Unbounded;
   package C renames Interfaces.C;
   package G renames Dasyure_Spool_Gauges;
   use type Ada.Real_Time.Time;
   use type Ada.Real_Time.Time_Span;
   use type C.int;
   use type C.long;
   use type System.Address;

   ---------------------------------------------------------------------
   --  The system calls the journal needs, and nothing else.

   O_WRONLY    : constant C.int := 1;
   O_CREAT     : constant C.int := 8#100#;
   O_EXCL      : constant C.int := 8#200#;
   O_APPEND    : constant C.int := 8#2000#;
   O_CLOEXEC   : constant C.int := 8#2000000#;
   SEEK_END    : constant C.int := 2;

   --  fsync on a directory is a guarantee, not a call every filesystem
   --  offers: an overlay or network one can answer EINVAL, and that means
   --  "not here", not "the entries are lost".  The file itself was written,
   --  synced and closed; what is missing is only the promise that its name
   --  survives a power cut.  Failing the whole checkpoint over it stops the
   --  spool from starting at all, which is worse than the weaker promise.
   EINVAL     : constant Integer := 22;
   EOPNOTSUPP : constant Integer := 95;

   function Directory_Sync_Unsupported (Errno : Integer) return Boolean is
     (Errno = EINVAL or else Errno = EOPNOTSUPP);

   function C_Open
     (Path : C.Strings.chars_ptr; Flags : C.int; Mode : C.int) return C.int
     with Import, Convention => C, External_Name => "open";
   function C_Write
     (FD : C.int; Buffer : System.Address; Count : C.size_t) return C.long
     with Import, Convention => C, External_Name => "write";
   function C_Fsync (FD : C.int) return C.int
     with Import, Convention => C, External_Name => "fsync";
   function C_Ftruncate (FD : C.int; Length : C.long) return C.int
     with Import, Convention => C, External_Name => "ftruncate";
   function C_Lseek (FD : C.int; Offset : C.long; Whence : C.int) return C.long
     with Import, Convention => C, External_Name => "lseek";
   function C_Close (FD : C.int) return C.int
     with Import, Convention => C, External_Name => "close";
   function C_Unlink (Path : C.Strings.chars_ptr) return C.int
     with Import, Convention => C, External_Name => "unlink";

   --  A directory is opened through opendir: the value of O_DIRECTORY is not
   --  the same on every architecture, and libc knows which is its own.
   function C_Opendir (Path : C.Strings.chars_ptr) return System.Address
     with Import, Convention => C, External_Name => "opendir";
   function C_Dirfd (Stream : System.Address) return C.int
     with Import, Convention => C, External_Name => "dirfd";
   function C_Closedir (Stream : System.Address) return C.int
     with Import, Convention => C, External_Name => "closedir";

   function Open_Path (Path : String; Flags : C.int) return C.int is
      Native : C.Strings.chars_ptr := C.Strings.New_String (Path);
      FD : constant C.int := C_Open (Native, Flags + O_CLOEXEC, 8#640#);
   begin
      C.Strings.Free (Native);
      return FD;
   end Open_Path;

   function Sync_Directory (Path : String; Errno : out Integer) return Boolean is
      --  Which of the three steps refused: the answer belongs in the line,
      --  or the next reader has to guess it the way this one had to.
      type Step_Kind is (At_Open, At_Fsync, At_Close);
      Native : C.Strings.chars_ptr := C.Strings.New_String (Path);
      Stream : constant System.Address := C_Opendir (Native);
      Step   : Step_Kind := At_Open;
      Synced : Boolean := False;
      Closed : Boolean := True;
   begin
      Errno := 0;
      if Stream = System.Null_Address then
         Errno := GNAT.OS_Lib.Errno;
         C.Strings.Free (Native);
      else
         C.Strings.Free (Native);
         Synced := C_Fsync (C_Dirfd (Stream)) = 0;
         if not Synced then
            Step := At_Fsync;
            Errno := GNAT.OS_Lib.Errno;
         end if;
         Closed := C_Closedir (Stream) = 0;
         if not Closed and then Synced then
            Step := At_Close;
            Errno := GNAT.OS_Lib.Errno;
            Synced := False;
         end if;
      end if;
      --  Only fsync may be missing from a filesystem.  A directory that
      --  cannot be opened or closed is a failure whatever the errno.
      if not (Synced and Closed)
        and then Step = At_Fsync
        and then Directory_Sync_Unsupported (Errno)
      then
         Dasyure_Log.Warn_XULF
           (Context => "spool.journal",
            Event   => "directory-sync-unsupported",
            Reason  => "filesystem-cannot-sync-directory",
            File    => "src/storage/dasyure_spool_journal.adb", Line => 1,
            Site    => "xulf-2c7f9e14-5a3b-4d81-9e60-b4d1c8a7f325",
            Extra   => Dasyure_Log.Field ("path", Path)
              & Dasyure_Log.Field ("step", Step_Kind'Image (Step))
              & Dasyure_Log.Field ("errno", Errno)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "path,step,errno,retry");
         Errno := 0;
         return True;
      end if;
      return Synced and Closed;
   end Sync_Directory;

   function Sync_Directory (Path : String) return Boolean is
      Ignored : Integer;
   begin
      return Sync_Directory (Path, Ignored);
   end Sync_Directory;

   function Unlink (Path : String) return Boolean is
      Native : C.Strings.chars_ptr := C.Strings.New_String (Path);
      Result : constant C.int := C_Unlink (Native);
   begin
      C.Strings.Free (Native);
      return Result = 0;
   end Unlink;

   --  Writes all of Data, however many calls it takes.
   function Write_All (FD : C.int; Data : String) return Boolean is
      Done : Natural := 0;
   begin
      while Done < Data'Length loop
         declare
            Wrote : constant C.long :=
              C_Write (FD, Data (Data'First + Done)'Address,
                       C.size_t (Data'Length - Done));
         begin
            if Wrote <= 0 then
               return False;
            end if;
            Done := Done + Natural (Wrote);
         end;
      end loop;
      return True;
   end Write_All;

   function Image (Value : Long_Long_Integer) return String is
      Text : constant String := Long_Long_Integer'Image (Value);
   begin
      return Text (Text'First + 1 .. Text'Last);
   end Image;

   function Directory (Base : String) return String is
     (Ada.Directories.Compose (Ada.Directories.Compose (Base, "spool"),
                               "journal"));

   function Staging_Directory (Base : String) return String is
     (Ada.Directories.Compose (Directory (Base), "staging"));

   function Segment_Name (Number : Positive) return String is
      Digits_Of : constant String := Image (Long_Long_Integer (Number));
   begin
      return "segment-" & (1 .. 10 - Digits_Of'Length => '0') & Digits_Of
        & ".log";
   end Segment_Name;

   --  The number of a segment's file name, 0 if it is not one.
   function Segment_Number (Name : String) return Natural is
   begin
      if Name'Length /= 22
        or else Name (Name'First .. Name'First + 7) /= "segment-"
        or else Name (Name'Last - 3 .. Name'Last) /= ".log"
      then
         return 0;
      end if;
      for Ch of Name (Name'First + 8 .. Name'First + 17) loop
         if Ch not in '0' .. '9' then
            return 0;
         end if;
      end loop;
      return Natural'Value (Name (Name'First + 8 .. Name'First + 17));
   exception
      when others =>
         return 0;
   end Segment_Number;

   procedure Log_Error
     (Event, Reason, Path : String; Retry : String; Errno : Integer) is
   begin
      Dasyure_Log.Error_XULF
        (Context => "spool.journal", Event => Event, Reason => Reason,
         File    => "src/storage/dasyure_spool_journal.adb", Line => 1,
         Site    => "xulf-2c7f9e14-5a3b-4d81-9e60-b4d1c8a7f325",
         Extra   => Dasyure_Log.Field ("path", Path)
           & Dasyure_Log.Field ("errno", Errno)
           & Dasyure_Log.Field ("retry", Retry),
         Required_Fields => "path,errno,retry");
   end Log_Error;

   --  The errno to name is the one the failed call left behind, not the one
   --  the thread happens to carry when the line is written: between the two
   --  there are a close, an unlink and a string free, each free to set it.
   procedure Log_Error (Event, Reason, Path : String; Retry : String) is
   begin
      Log_Error (Event, Reason, Path, Retry, GNAT.OS_Lib.Errno);
   end Log_Error;

   ---------------------------------------------------------------------
   --  The hand-off: lines waiting to be written, and how far the disk
   --  has them.

   type Pending is record
      Ticket : Seq;
      Prev   : Seq;
      Holds  : Boolean;
      Line   : Unbounded_String;
   end record;

   package Pending_Vectors is new Ada.Containers.Vectors
     (Index_Type => Positive, Element_Type => Pending);

   type Parity is mod 2;

   --  Batches the writer gave up on, whole: their lines were cut from
   --  the file and the cut made durable, so they are not on the disk and
   --  never will be.  Kept for the waiters; the oldest go first.
   type Ticket_Range is record
      First, Last : Seq;
   end record;

   package Range_Vectors is new Ada.Containers.Vectors
     (Index_Type => Positive, Element_Type => Ticket_Range);

   Max_Refused_Ranges : constant := 4_096;

   function In_Ranges
     (Ranges : Range_Vectors.Vector; Ticket : Seq) return Boolean is
   begin
      for R of Ranges loop
         if Ticket in R.First .. R.Last then
            return True;
         end if;
      end loop;
      return False;
   end In_Ranges;

   --  Written by the writer task alone; read by anybody.
   Segments_Cell : Natural := 0 with Atomic;
   Written_Cell  : Long_Long_Integer := 0 with Atomic;
   Fsync_Cell    : Natural := 0 with Atomic;
   --  When the batch being written began, in microseconds of the
   --  monotonic clock; 0 while the writer waits for lines.  Written by
   --  the writer task alone: a publication from HTTP reads it and turns
   --  away at once when the journal is stuck (doc/spool-memory.md).
   Busy_Since_Cell : Long_Long_Integer := 0 with Atomic;
   --  Written only inside Hand_Off's own operations.
   Waiting_Cell  : Natural := 0 with Atomic;

   function Open_Segments return Natural is (Segments_Cell);
   function Lines_Written return Long_Long_Integer is (Written_Cell);
   function Last_Fsync_Ms return Natural is (Fsync_Cell);

   Epoch : constant Ada.Real_Time.Time := Ada.Real_Time.Clock;

   --  Microseconds since the package started, never 0.
   function Monotonic_Us return Long_Long_Integer is
     (Long_Long_Integer
        (Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Epoch)
         * 1_000_000.0) + 1);

   function Busy_For return Duration is
      Began : constant Long_Long_Integer := Busy_Since_Cell;
   begin
      if Began = 0 then
         return 0.0;
      end if;
      return Duration (Long_Long_Integer'Max (Monotonic_Us - Began, 0))
        / 1_000_000;
   end Busy_For;

   protected Hand_Off is
      entry Submit
        (Line   : String;
         Prev   : Seq;
         Holds  : Boolean;
         Ticket : out Seq);
      entry Take (Batch : out Pending_Vectors.Vector);
      entry Collect (Batch : in out Pending_Vectors.Vector);
      --  Every ticket up to Upto is settled: on the disk, but for the
      --  refused ranges.
      procedure Mark_Durable (Upto : Seq);
      --  The batch First .. Last is not on the disk and never will be.
      procedure Mark_Refused (First, Last : Seq);
      procedure Set_Next (Next : Seq);
      entry Await (Ticket : Seq; Result : out Outcome);
   private
      entry Wait_Settled (Parity) (Ticket : Seq; Result : out Outcome);
      Lines   : Pending_Vectors.Vector;
      Bytes   : Natural := 0;
      Next    : Seq := 1;
      Settled : Seq := 0;
      Refused : Range_Vectors.Vector;
      --  The newest ticket of a refused range dropped to keep the list
      --  bounded: a ticket at or under it, in no kept range, cannot be
      --  told durable from refused any more, and is answered neither.
      Dropped_Upto : Seq := 0;
      Current : Parity := 0;
   end Hand_Off;

   protected body Hand_Off is
      entry Submit
        (Line   : String;
         Prev   : Seq;
         Holds  : Boolean;
         Ticket : out Seq)
        when Bytes < Max_Pending_Bytes is
      begin
         Ticket := Next;
         Next := Next + 1;
         Lines.Append (Pending'
           (Ticket => Ticket, Prev => Prev, Holds => Holds,
             Line => To_Unbounded_String (Line)));
         Bytes := Bytes + Line'Length;
         Waiting_Cell := Natural (Lines.Length);
      end Submit;

      entry Take (Batch : out Pending_Vectors.Vector)
        when not Lines.Is_Empty is
      begin
         Batch := Lines;
         Lines.Clear;
         Bytes := 0;
         Waiting_Cell := 0;
      end Take;

      entry Collect (Batch : in out Pending_Vectors.Vector)
        when not Lines.Is_Empty is
      begin
         for Item of Lines loop
            Batch.Append (Item);
         end loop;
         Lines.Clear;
         Bytes := 0;
         Waiting_Cell := 0;
      end Collect;

      procedure Mark_Durable (Upto : Seq) is
      begin
         if Upto > Settled then
            Settled := Upto;
         end if;
         Current := Current + 1;
      end Mark_Durable;

      procedure Mark_Refused (First, Last : Seq) is
      begin
         if Natural (Refused.Length) >= Max_Refused_Ranges then
            if Refused.First_Element.Last > Dropped_Upto then
               Dropped_Upto := Refused.First_Element.Last;
            end if;
            Refused.Delete_First;
         end if;
         Refused.Append (Ticket_Range'(First => First, Last => Last));
         if Last > Settled then
            Settled := Last;
         end if;
         Current := Current + 1;
      end Mark_Refused;

      procedure Set_Next (Next : Seq) is
      begin
         Hand_Off.Next := Next;
         Settled := Next - 1;
      end Set_Next;

      entry Await (Ticket : Seq; Result : out Outcome) when True is
      begin
         if Settled < Ticket then
            requeue Wait_Settled (Current) with abort;
         end if;
         Result := (if In_Ranges (Refused, Ticket) then Refused_Line
                    elsif Ticket <= Dropped_Upto then Pending_Line
                    else Durable_Line);
      end Await;

      entry Wait_Settled (for P in Parity) (Ticket : Seq; Result : out Outcome)
        when P /= Current is
      begin
         if Settled < Ticket then
            requeue Wait_Settled (Current) with abort;
         end if;
         Result := (if In_Ranges (Refused, Ticket) then Refused_Line
                    elsif Ticket <= Dropped_Upto then Pending_Line
                    else Durable_Line);
      end Wait_Settled;
   end Hand_Off;

   procedure Submit
     (Line     : String;
      Prev     : Seq;
      Holds    : Boolean;
      Wait     : Duration;
      Ticket   : out Seq;
      Accepted : out Boolean)
   is
   begin
      Ticket := 0;
      Accepted := False;
      if Line'Length < 2 or else Line (Line'First) /= '{' then
         return;
      end if;
      select
         Hand_Off.Submit (Line, Prev, Holds, Ticket);
         Accepted := True;
      or
         delay Wait;
      end select;
   end Submit;

   procedure Await
     (Ticket : Seq;
      Wait   : Duration;
      Result : out Outcome) is
   begin
      Result := Pending_Line;
      select
         Hand_Off.Await (Ticket, Result);
      or
         delay Wait;
         Result := Pending_Line;
         return;
      end select;
      if Result = Pending_Line then
         --  Settled, but in a refused range the writer no longer keeps:
         --  neither answer is sure, so neither is given, and the waiter
         --  waits its whole slice rather than turn round at once.
         delay Wait;
      end if;
   end Await;

   ---------------------------------------------------------------------
   --  Start-up.

   package Number_Sets is new Ada.Containers.Ordered_Sets (Positive);

   function Segments (Base : String; Listed : out Boolean)
     return Number_Sets.Set
   is
      Found : Number_Sets.Set;
      Search : Ada.Directories.Search_Type;
      Item : Ada.Directories.Directory_Entry_Type;
   begin
      Listed := False;
      if not Ada.Directories.Exists (Directory (Base)) then
         Listed := True;
         return Found;
      end if;
      Ada.Directories.Start_Search
        (Search, Directory (Base), "segment-*.log",
         [Ada.Directories.Ordinary_File => True, others => False]);
      while Ada.Directories.More_Entries (Search) loop
         Ada.Directories.Get_Next_Entry (Search, Item);
         declare
            Number : constant Natural :=
              Segment_Number (Ada.Directories.Simple_Name (Item));
         begin
            if Number > 0 then
               Found.Include (Number);
            end if;
         end;
      end loop;
      Ada.Directories.End_Search (Search);
      Listed := True;
      return Found;
   exception
      when others =>
         Listed := False;
         return Found;
   end Segments;

   function Read_File (Path : String) return String is
      use Ada.Streams.Stream_IO;
      File : File_Type;
   begin
      Open (File, In_File, Path);
      declare
         Data : String (1 .. Natural (Size (File)));
      begin
         if Data'Length > 0 then
            String'Read (Stream (File), Data);
         end if;
         Close (File);
         return Data;
      end;
   exception
      when others =>
         if Is_Open (File) then
            Close (File);
         end if;
         raise;
   end Read_File;

   procedure Read_All
     (Base         : String;
      Visit        : not null access procedure
        (Line : String; Complete : Boolean);
      Last_Segment : out Natural;
      Success      : out Boolean)
   is
      Listed : Boolean;
      Found : constant Number_Sets.Set := Segments (Base, Listed);
   begin
      Last_Segment := 0;
      Success := False;
      if not Listed then
         Log_Error ("read-failed", "journal-not-listed", Directory (Base),
                    "next-attempt");
         return;
      end if;
      for Number of Found loop
         declare
            Path : constant String :=
              Ada.Directories.Compose (Directory (Base), Segment_Name (Number));
            Data : constant String := Read_File (Path);
            First : Positive := Data'First;
         begin
            for Index in Data'Range loop
               if Data (Index) = ASCII.LF then
                  if Index > First then
                     Visit (Data (First .. Index - 1), True);
                  end if;
                  First := Index + 1;
               end if;
            end loop;
            if First <= Data'Last then
               --  No newline: written while the process stopped.  It was
               --  never confirmed to anybody.
               Visit (Data (First .. Data'Last), False);
            end if;
            Last_Segment := Number;
         end;
      end loop;
      Success := True;
   exception
      when Error : others =>
         Success := False;
         Log_Error ("read-failed", Ada.Exceptions.Exception_Name (Error),
                    Directory (Base), "next-attempt");
   end Read_All;

   function Numbered (Ticket : Seq; Line : String) return String is
     ("{""s"":" & Image (Ticket)
      & (if Line'Length > 2 then "," else "")
      & Line (Line'First + 1 .. Line'Last) & ASCII.LF);

   --  Flush Buffer once it reaches this size, so a segment of any size
   --  is written with a bounded amount of memory.
   Checkpoint_Flush_Bytes : constant := 64 * 1024;

   procedure Close_Checkpoint_FD (Handle : in out Checkpoint) is
   begin
      if Handle.FD >= 0 then
         declare
            Ignored : constant C.int := C_Close (C.int (Handle.FD));
         begin
            Handle.FD := -1;
            Handle.Opened := False;
         end;
      end if;
   end Close_Checkpoint_FD;

   procedure Abort_Checkpoint (Handle : in out Checkpoint) is
      Was_Open : constant Boolean := Handle.Opened;
      Path : constant String := To_String (Handle.Path);
   begin
      Close_Checkpoint_FD (Handle);
      Handle.Buffer := Null_Unbounded_String;
      Handle.Failed := False;
      if Was_Open and then not Unlink (Path) then
         Log_Error ("checkpoint-failed", "unlink-partial", Path,
                    "next-start");
      end if;
   end Abort_Checkpoint;

   procedure Begin_Checkpoint
     (Base         : String;
      Last_Segment : Natural;
      First_Seq    : Seq;
      Handle       : out Checkpoint;
      Success      : out Boolean)
   is
      Dir : constant String := Directory (Base);
      Path : constant String :=
        Ada.Directories.Compose
          (Dir, Segment_Name (Positive (Last_Segment + 1)));
   begin
      Handle.Base := To_Unbounded_String (Base);
      Handle.Dir := To_Unbounded_String (Dir);
      Handle.Path := To_Unbounded_String (Path);
      Handle.Buffer := Null_Unbounded_String;
      Handle.FD := -1;
      Handle.Ticket := First_Seq;
      Handle.Line_Count := 0;
      Handle.Last_Segment := Last_Segment;
      Handle.Opened := False;
      Handle.Failed := False;
      Success := False;
      Ada.Directories.Create_Path (Staging_Directory (Base));
      Handle.FD :=
        Integer (Open_Path (Path, O_WRONLY + O_CREAT + O_EXCL));
      if Handle.FD < 0 then
         Log_Error ("checkpoint-failed", "open", Path, "next-attempt");
         return;
      end if;
      Handle.Opened := True;
      Success := True;
   exception
      when Error : others =>
         Success := False;
         Log_Error ("checkpoint-failed", Ada.Exceptions.Exception_Name (Error),
                    Path, "next-attempt");
         Abort_Checkpoint (Handle);
   end Begin_Checkpoint;

   procedure Write_Checkpoint_Line
     (Handle  : in out Checkpoint;
      Line    : String;
      Success : in out Boolean)
   is
   begin
      if not Success or else not Handle.Opened or else Handle.Failed then
         Success := False;
         return;
      end if;
      Append (Handle.Buffer, Numbered (Handle.Ticket, Line));
      Handle.Ticket := Handle.Ticket + 1;
      Handle.Line_Count := Handle.Line_Count + 1;
      if Length (Handle.Buffer) >= Checkpoint_Flush_Bytes then
         if not Write_All (C.int (Handle.FD), To_String (Handle.Buffer)) then
            Handle.Failed := True;
            Success := False;
            return;
         end if;
         Handle.Buffer := Null_Unbounded_String;
      end if;
   exception
      when Error : others =>
         Handle.Failed := True;
         Success := False;
         Log_Error ("checkpoint-failed",
                    Ada.Exceptions.Exception_Name (Error),
                    To_String (Handle.Path), "next-attempt");
   end Write_Checkpoint_Line;

   procedure Finish_Checkpoint
     (Handle  : in out Checkpoint;
      Segment : out Positive;
      Success : out Boolean)
   is
      Dir : constant String := To_String (Handle.Dir);
      Path : constant String := To_String (Handle.Path);
      Written : Boolean;
   begin
      Segment := Positive (Handle.Last_Segment + 1);
      Success := False;
      if not Handle.Opened or else Handle.Failed then
         Abort_Checkpoint (Handle);
         return;
      end if;
      --  Four calls can refuse, and they used to answer as one "write or
      --  sync" with whichever errno the thread carried afterwards.  An
      --  aarch64 runner failed here with EINVAL and the line could not say
      --  whether the write, the file's fsync, the close or the directory's
      --  fsync was the one that refused it.  Each is named now, with the
      --  errno its own call left behind.
      declare
         Err_Write  : Integer := 0;
         Err_Fsync  : Integer := 0;
         Err_Close  : Integer := 0;
         Err_Dir    : Integer := 0;
         Wrote      : Boolean;
         Synced     : Boolean := False;
         Closed     : Boolean;
         Dir_Synced : Boolean;
      begin
         Wrote := Write_All (C.int (Handle.FD), To_String (Handle.Buffer));
         if not Wrote then
            Err_Write := GNAT.OS_Lib.Errno;
         else
            Synced := C_Fsync (C.int (Handle.FD)) = 0;
            if not Synced then
               Err_Fsync := GNAT.OS_Lib.Errno;
            end if;
         end if;
         Closed := C_Close (C.int (Handle.FD)) = 0;
         if not Closed then
            Err_Close := GNAT.OS_Lib.Errno;
         end if;
         Handle.FD := -1;
         Handle.Opened := False;
         Handle.Buffer := Null_Unbounded_String;
         Dir_Synced := Sync_Directory (Dir, Err_Dir);
         Written :=
           Wrote and then Synced and then Closed and then Dir_Synced;
         if not Wrote then
            Log_Error ("checkpoint-failed", "write", Path, "next-attempt",
                       Err_Write);
         elsif not Synced then
            Log_Error ("checkpoint-failed", "fsync", Path, "next-attempt",
                       Err_Fsync);
         elsif not Closed then
            Log_Error ("checkpoint-failed", "close", Path, "next-attempt",
                       Err_Close);
         elsif not Dir_Synced then
            Log_Error ("checkpoint-failed", "sync-directory", Path,
                       "next-attempt", Err_Dir);
         end if;
      end;
      if not Written then
         if not Unlink (Path) then
            Log_Error ("checkpoint-failed", "unlink-partial", Path, "next-start");
         end if;
         return;
      end if;
      --  The checkpoint holds every live message: what came before it can
      --  go.  A segment that fails to go is read again at the next start
      --  and changes nothing, since every line in it is older.
      declare
         Listed : Boolean;
         Found : constant Number_Sets.Set :=
           Segments (To_String (Handle.Base), Listed);
      begin
         for Number of Found loop
            exit when Number >= Segment;
            if not Unlink (Ada.Directories.Compose
                             (Dir, Segment_Name (Number)))
            then
               Log_Error ("segment-not-removed", "unlink",
                          Segment_Name (Number), "next-start");
            end if;
         end loop;
         if not Sync_Directory (Dir) then
            Log_Error ("segment-not-removed", "sync-directory", Dir,
                       "next-start");
         end if;
      end;
      Success := True;
   exception
      when Error : others =>
         Success := False;
         Log_Error ("checkpoint-failed", Ada.Exceptions.Exception_Name (Error),
                    Path, "next-attempt");
         if Handle.Opened then
            Close_Checkpoint_FD (Handle);
            if not Unlink (Path) then
               Log_Error ("checkpoint-failed", "unlink-partial", Path,
                          "next-start");
            end if;
         end if;
         Handle.Buffer := Null_Unbounded_String;
   end Finish_Checkpoint;

   ---------------------------------------------------------------------
   --  The writer.

   task body Writer is
      Root : Unbounded_String;
      --  Segment numbers are contiguous, Oldest .. Current; slot
      --  Number mod Max_Segments holds its first line and its count of
      --  lines that are still records.
      type Segment_Row is array (0 .. Max_Segments - 1) of Seq;
      type Count_Row is array (0 .. Max_Segments - 1) of Natural;
      First_Of : Segment_Row := [others => 0];
      Held     : Count_Row := [others => 0];
      Oldest   : Positive := 1;
      Current  : Positive := 1;
      Size     : C.long := 0;
      FD       : C.int := -1;
      --  The batch being written.  A new one is taken only once this one
      --  is settled: written, or refused whole.
      Batch    : Pending_Vectors.Vector;
      Last_Written : Seq := 0;
      --  Bytes may have reached the file past Size: cut them before
      --  anything else is written.
      Dirty    : Boolean := False;
      --  The batches refused, for the lines that name one as their
      --  previous record: nothing of theirs was counted.
      Refused  : Range_Vectors.Vector;
      Opened_At : Ada.Real_Time.Time := Ada.Real_Time.Clock;

      type Batch_Outcome is (Written, Refused_Whole, Unsettled);
      Write_Attempts : constant := 3;

      function Slot (Number : Positive) return Natural is
        (Number mod Max_Segments);

      function Path_Of (Number : Positive) return String is
        (Ada.Directories.Compose (Directory (To_String (Root)),
                                  Segment_Name (Number)));

      function Open_Current return Boolean is
      begin
         FD := Open_Path (Path_Of (Current), O_WRONLY + O_CREAT + O_APPEND);
         if FD < 0 then
            Log_Error ("open-failed", "open", Path_Of (Current), "true");
            return False;
         end if;
         Size := C_Lseek (FD, 0, SEEK_END);
         if Size < 0 then
            Log_Error ("open-failed", "lseek", Path_Of (Current), "true");
            declare
               Ignored : constant C.int := C_Close (FD);
            begin
               FD := -1;
            end;
            return False;
         end if;
         return True;
      end Open_Current;

      --  The segment a line numbered Ticket was written in.
      function Segment_Of (Ticket : Seq) return Natural is
      begin
         for Number in reverse Oldest .. Current loop
            if First_Of (Slot (Number)) <= Ticket then
               return Number;
            end if;
         end loop;
         return 0;
      end Segment_Of;

      --  The file back to Size, durably: what a failed write left past it
      --  is gone.  False when that cannot be made sure of.
      function Cut_Back return Boolean is
      begin
         if FD < 0 and then not Open_Current then
            FD := -1;
            return False;
         end if;
         if C_Ftruncate (FD, Size) /= 0 or else C_Fsync (FD) /= 0 then
            Log_Error ("truncate-failed", "ftruncate-or-fsync",
                       Path_Of (Current), "true");
            if C_Close (FD) /= 0 then
               null;
            end if;
            FD := -1;
            return False;
         end if;
         Dirty := False;
         return True;
      end Cut_Back;

      procedure Count (Text_Length : Natural) is
      begin
         Size := Size + C.long (Text_Length);
         for Item of Batch loop
            if Item.Prev > 0 and then not In_Ranges (Refused, Item.Prev) then
               declare
                  Number : constant Natural := Segment_Of (Item.Prev);
               begin
                  if Number > 0 and then Held (Slot (Number)) > 0 then
                     Held (Slot (Number)) := Held (Slot (Number)) - 1;
                  else
                     Dasyure_Log.Error_XULF
                       (Context => "spool.journal", Event => "count-mismatch",
                        Reason  => "previous-record-not-held",
                        File    => "src/storage/dasyure_spool_journal.adb",
                        Line    => 2,
                        Site    => "xulf-6d3a0f82-1e9c-4b57-8a24-c5f7e0b3d916",
                        Extra   => Dasyure_Log.Field
                          ("prev", Image (Item.Prev))
                          & Dasyure_Log.Field ("retry", "false"),
                        Required_Fields => "prev,retry");
                  end if;
               end;
            end if;
            if Item.Holds then
               Held (Slot (Current)) := Held (Slot (Current)) + 1;
            end if;
            Last_Written := Item.Ticket;
         end loop;
      end Count;

      --  The batch, written and fsynced in one go, tried Write_Attempts
      --  times.  Written: on the disk.  Refused_Whole: none of it is on
      --  the disk, the file cut back durably.  Unsettled: a failure whose
      --  bytes could not be cut away; the batch stays, and is tried again.
      procedure Write_Batch (Result : out Batch_Outcome) is
         Text : Unbounded_String;
         Fsync_Began : Ada.Real_Time.Time;
      begin
         for Item of Batch loop
            Append (Text, Numbered (Item.Ticket, To_String (Item.Line)));
         end loop;
         for Attempt in 1 .. Write_Attempts loop
            if Dirty and then not Cut_Back then
               Result := Unsettled;
               return;
            end if;
            if FD < 0 and then not Open_Current then
               FD := -1;
            end if;
            G.Doing (G.G_Journal, G.Op_Journal_Write);
            if FD >= 0 then
               Dirty := True;
               if Write_All (FD, To_String (Text))
                 and then not Dasyure_Fault_Hang.Fails
                   (Dasyure_Fault_Hang.Journal_Write, Path_Of (Current))
               then
                  G.Doing (G.G_Journal, G.Op_Journal_Fsync);
                  Dasyure_Fault_Hang.Hang
                    (Dasyure_Fault_Hang.Journal_Fsync, Path_Of (Current));
                  Dasyure_Fault_Hang.Slow
                    (Dasyure_Fault_Hang.Journal_Fsync_Slow,
                     Path_Of (Current));
                  Fsync_Began := Ada.Real_Time.Clock;
                  if C_Fsync (FD) = 0 then
                     Fsync_Cell := Natural
                       (Ada.Real_Time.To_Duration
                          (Ada.Real_Time.Clock - Fsync_Began) * 1000.0);
                     Dirty := False;
                     Count (Length (Text));
                     Written_Cell := Written_Cell
                       + Long_Long_Integer (Batch.Length);
                     Segments_Cell := Current - Oldest + 1;
                     Result := Written;
                     return;
                  end if;
               end if;
            end if;
            Log_Error ("write-failed", "write-or-fsync", Path_Of (Current),
                       (if Attempt < Write_Attempts then "true"
                        else "refused-to-waiters"));
            G.Doing (G.G_Journal, G.Op_Retrying_After_Error);
            delay 1.0;
         end loop;
         Result := (if not Dirty or else Cut_Back then Refused_Whole
                    else Unsettled);
      end Write_Batch;

      --  A segment is closed when it is full, or when it has held lines
      --  for Rotate_After: so what an ended message wrote leaves the disk
      --  within seconds of the last record in its segment going, and a
      --  purge is not kept waiting by a segment that is never full.
      procedure Rotate is
      begin
         if Size = 0
           or else Dirty
           or else (Size < Segment_Limit_Bytes
                    and then Ada.Real_Time.Clock - Opened_At
                      < Ada.Real_Time.To_Time_Span (Rotate_After))
         then
            return;
         end if;
         if Current - Oldest + 1 >= Max_Segments then
            Dasyure_Log.Error_XULF
              (Context => "spool.journal", Event => "rotate-refused",
               Reason  => "too-many-segments",
               File    => "src/storage/dasyure_spool_journal.adb",
               Line    => 3,
               Site    => "xulf-9a4e1b70-2d6c-4f83-b5e1-7c0d9f2a6e48",
               Extra   => Dasyure_Log.Field ("oldest", Oldest)
                 & Dasyure_Log.Field ("current", Current)
                 & Dasyure_Log.Field ("retry", "true"),
               Required_Fields => "oldest,current,retry");
            return;
         end if;
         G.Doing (G.G_Journal, G.Op_Journal_Rotate);
         if FD >= 0 and then C_Close (FD) /= 0 then
            null;
         end if;
         FD := -1;
         Current := Current + 1;
         Opened_At := Ada.Real_Time.Clock;
         First_Of (Slot (Current)) := Last_Written + 1;
         Held (Slot (Current)) := 0;
         if not Open_Current then
            FD := -1;
         end if;
         if not Sync_Directory (Directory (To_String (Root))) then
            Log_Error ("rotate-failed", "sync-directory",
                       Directory (To_String (Root)), "true");
         end if;
      end Rotate;

      --  Segments nobody's record is in any more, oldest first, and only
      --  while every older one is gone too: a line of a removed segment
      --  must never be the last one left about a message.
      procedure Remove_Spent is
      begin
         while Oldest < Current and then Held (Slot (Oldest)) = 0 loop
            if not Unlink (Path_Of (Oldest)) then
               Log_Error ("segment-not-removed", "unlink", Path_Of (Oldest),
                          "next-batch");
               exit;
            end if;
            Oldest := Oldest + 1;
         end loop;
         Segments_Cell := Current - Oldest + 1;
      end Remove_Spent;

      Outcome_Of_Batch : Batch_Outcome;
   begin
      accept Start
        (Base     : String;
         Segment  : Positive;
         First    : Seq;
         Next_Seq : Seq;
         Holding  : Natural)
      do
         Root := To_Unbounded_String (Base);
         Oldest := Segment;
         Current := Segment;
         First_Of (Slot (Segment)) := First;
         Held (Slot (Segment)) := Holding;
         Last_Written := Next_Seq - 1;
         Hand_Off.Set_Next (Next_Seq);
      end Start;
      if not Open_Current then
         FD := -1;
      end if;
      loop
         begin
            if Batch.Is_Empty then
               G.Doing (G.G_Journal, G.Op_Waiting_For_Work);
               G.Set_Backlog (G.G_Journal, 0);
               --  Lines to write, or, after Rotate_After without any, a
               --  look at whether the segment with lines is due to close.
               select
                  Hand_Off.Take (Batch);
               or
                  delay Rotate_After;
                  null;
               end select;
            end if;
            if not Batch.Is_Empty then
               --  Give the rest of a burst a moment to arrive: lines
               --  handed while a worker goes on to its next transition
               --  share this write and this fsync.
               select
                  Hand_Off.Collect (Batch);
               or
                  delay Group_Linger;
                  null;
               end select;
               G.Set_Backlog (G.G_Journal, Natural (Batch.Length));
               Busy_Since_Cell := Monotonic_Us;
               Write_Batch (Outcome_Of_Batch);
               Busy_Since_Cell := 0;
               case Outcome_Of_Batch is
                  when Written =>
                     Hand_Off.Mark_Durable (Batch.Last_Element.Ticket);
                     G.Advance (G.G_Journal);
                     Batch.Clear;
                  when Refused_Whole =>
                     --  Not on the disk, and never will be: each waiter
                     --  learns its line was refused and keeps its
                     --  message where it was.
                     if Natural (Refused.Length) >= Max_Refused_Ranges then
                        Refused.Delete_First;
                     end if;
                     Refused.Append
                       (Ticket_Range'(First => Batch.First_Element.Ticket,
                         Last  => Batch.Last_Element.Ticket));
                     Hand_Off.Mark_Refused
                       (Batch.First_Element.Ticket, Batch.Last_Element.Ticket);
                     Batch.Clear;
                  when Unsettled =>
                     --  The batch stays; nothing is marked past it, and
                     --  no other batch is taken before it.
                     delay 1.0;
               end case;
            end if;
            Rotate;
            Remove_Spent;
         exception
            when Error : others =>
               --  Whatever was taken is still in Batch, and Dirty says
               --  whether the file must be cut first: the next turn writes
               --  it, and takes nothing new before.
               Dasyure_Log.Error_XULF
                 (Context => "spool.journal", Event => "cycle-failed",
                  Reason  => Ada.Exceptions.Exception_Name (Error),
                  File    => "src/storage/dasyure_spool_journal.adb",
                  Line    => 4,
                  Site    => "xulf-0f5b8e23-7c1a-4d96-a3e2-9b4c6d1f7a50",
                  Extra   => Dasyure_Log.Field ("retry", "true"),
                  Required_Fields => "retry");
               delay 1.0;
         end;
      end loop;
   end Writer;

   function Pending_Lines return Natural is (Waiting_Cell);

end Dasyure_Spool_Journal;
