with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Containers.Indefinite_Vectors;
with Ada.Strings.Hash;
with Ada.Real_Time;
with Ada.Task_Identification;
with Ada.Exceptions;
with Ada.IO_Exceptions;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Text_IO;

with GNAT.Directory_Operations;
with GNAT.OS_Lib;

with Interfaces.C;
with Interfaces.C.Strings;
with System;

with Dasyure_Fault_Hang;
with Dasyure_FS_Test_Hooks;
with Dasyure_Log;

with Dasyure_Spool_Move_Helpers;

package body Dasyure_FS is
   use Ada.Strings.Unbounded;
   use type Ada.Directories.File_Kind;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Task_Identification.Task_Id;
   use type GNAT.OS_Lib.File_Descriptor;
   use type Interfaces.C.int;
   use type Interfaces.C.Strings.chars_ptr;
   use type Dasyure_FS_Helpers.Atomic_Replace_Outcome;
   use type Dasyure_FS_Helpers.Filesystem_Entry_Kind;
   use type Dasyure_FS_Helpers.Path_Probe_Status;

   package C renames Interfaces.C;
   package C_Strings renames Interfaces.C.Strings;

   Owner_Read_Write_Only : constant := 8#600#;

   function C_Chmod
     (Path : C_Strings.chars_ptr; Mode : C.int) return C.int
     with Import, Convention => C, External_Name => "chmod";

   function C_Utime
     (Path  : C_Strings.chars_ptr;
      Times : System.Address) return C.int
     with Import, Convention => C, External_Name => "utime";

   function C_Open
     (Path  : C_Strings.chars_ptr;
      Flags : C.int) return C.int
     with Import, Convention => C, External_Name => "open";

   function C_Open_Create
     (Path  : C_Strings.chars_ptr;
      Flags : C.int;
      Mode  : C.int) return C.int
     with Import, Convention => C, External_Name => "open";

   function C_Fsync (FD : C.int) return C.int
     with Import, Convention => C, External_Name => "fsync";

   function C_Close (FD : C.int) return C.int
     with Import, Convention => C, External_Name => "close";

   function C_Rename
     (Source : C_Strings.chars_ptr;
      Target : C_Strings.chars_ptr) return C.int
     with Import, Convention => C, External_Name => "rename";

   function C_Renameat2
     (Old_Dir_FD : C.int;
      Source     : C_Strings.chars_ptr;
      New_Dir_FD : C.int;
      Target     : C_Strings.chars_ptr;
      Flags      : C.unsigned) return C.int
     with Import, Convention => C, External_Name => "renameat2";

   function C_Mkdir
     (Path : C_Strings.chars_ptr;
      Mode : C.int) return C.int
     with Import, Convention => C, External_Name => "mkdir";

   function C_Unlink (Path : C_Strings.chars_ptr) return C.int
     with Import, Convention => C, External_Name => "unlink";

   function C_Rmdir (Path : C_Strings.chars_ptr) return C.int
     with Import, Convention => C, External_Name => "rmdir";

   function C_Access
     (Path : C_Strings.chars_ptr;
      Mode : C.int) return C.int
     with Import, Convention => C, External_Name => "access";

   Read_Only_Flag : constant C.int := 0;
   Write_Only_Flag : constant C.int := 1;
   Create_Flag : constant C.int := 16#40#;
   Exclusive_Flag : constant C.int := 16#80#;
   Close_On_Exec_Flag : constant C.int := 16#8_0000#;
   At_Current_Working_Directory : constant C.int := -100;
   Rename_No_Replace_Flag : constant C.unsigned := 1;
   Error_No_Entry : constant Integer := 2;
   Error_Not_Directory : constant Integer := 20;
   Error_Already_Exists : constant Integer := 17;
   Error_Invalid_Argument : constant Integer := 22;
   Error_Not_Implemented : constant Integer := 38;
   Error_Not_Supported : constant Integer := 95;
   Error_Directory_Not_Empty : constant Integer := 39;
   Owner_Directory_Only : constant C.int := 8#700#;
   File_Exists_Mode : constant C.int := 0;

   function Rename_No_Replace_Native
     (Source : String;
      Target : String;
      Error  : out Integer;
      Quiet_If_Missing : Boolean := False) return Boolean;

   --  Quiet_If_Missing: a file that is not there is the caller's to
   --  judge, and is not logged.
   function Sync_Native_Path
     (Path : String; Quiet_If_Missing : Boolean := False) return Boolean
   is
      Native_Path : C_Strings.chars_ptr := C_Strings.New_String (Path);
      FD          : C.int;
      Sync_Result : C.int;
      Close_Result : C.int;
      Sync_Error : Integer := 0;
      Open_Error : Integer := 0;
   begin
      FD := C_Open (Native_Path, Read_Only_Flag);
      Open_Error := (if FD < 0 then GNAT.OS_Lib.Errno else 0);
      C_Strings.Free (Native_Path);

      if FD < 0 and then Quiet_If_Missing and then Open_Error = Error_No_Entry then
         return False;
      elsif FD < 0 then
         Dasyure_Log.Error_XULF
           (Context => "fs.sync", Event => "open-failed",
            Reason => "native-open-error",
            File => "src/helpers/dasyure_fs.adb", Line => 1,
            Site => "xulf-d86e24a3-cf7c-468a-b78e-d8201ef480c5",
            Extra => Dasyure_Log.Field ("action", "open-for-sync")
              & Dasyure_Log.Field ("target", Path)
              & Dasyure_Log.Field ("errno", Open_Error)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "action,target,errno,retry");
         return False;
      end if;

      Sync_Result := C_Fsync (FD);
      if Sync_Result /= 0 then
         Sync_Error := GNAT.OS_Lib.Errno;
      end if;
      Close_Result := C_Close (FD);
      if Sync_Result /= 0 or else Close_Result /= 0 then
         Dasyure_Log.Error_XULF
           (Context => "fs.sync", Event => "sync-failed",
            Reason => "native-sync-or-close-error",
            File => "src/helpers/dasyure_fs.adb", Line => 1,
            Site => "xulf-227ea68c-6908-4c74-8bba-0fe794858efa",
            Extra => Dasyure_Log.Field
              ("action", (if Sync_Result /= 0 then "fsync" else "close-after-sync"))
              & Dasyure_Log.Field ("target", Path)
              & Dasyure_Log.Field
                ("errno", (if Sync_Result /= 0 then Sync_Error else GNAT.OS_Lib.Errno))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "action,target,errno,retry");
      end if;
      return Sync_Result = 0 and then Close_Result = 0;
   exception
      when others =>
         if Native_Path /= C_Strings.Null_Ptr then
            C_Strings.Free (Native_Path);
         end if;
         return False;
   end Sync_Native_Path;

   function Atomic_Replace_Native
     (Source : String;
      Target : String) return Boolean
   is
      Native_Source : C_Strings.chars_ptr := C_Strings.New_String (Source);
      --  Made in the body, so the handler frees the first if this fails.
      Native_Target : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Result : C.int;
   begin
      Native_Target := C_Strings.New_String (Target);
      Result := C_Rename (Native_Source, Native_Target);
      C_Strings.Free (Native_Source);
      C_Strings.Free (Native_Target);
      return Result = 0;
   exception
      when others =>
         if Native_Source /= C_Strings.Null_Ptr then
            C_Strings.Free (Native_Source);
         end if;
         if Native_Target /= C_Strings.Null_Ptr then
            C_Strings.Free (Native_Target);
         end if;
         return False;
   end Atomic_Replace_Native;

   --  The writer's part of a temporary file's name: unique to the task,
   --  which no other running task shares, and to the write, by the
   --  clock.  "<file>.tmp" was everybody's: two tasks writing one file
   --  at once would have prepared it in the same place.
   function Writer_Token return String is
      Image : constant String :=
        Ada.Task_Identification.Image (Ada.Task_Identification.Current_Task);
      Kept : String (1 .. Image'Length);
      Last : Natural := 0;
      Seconds : Ada.Real_Time.Seconds_Count;
      Fraction : Ada.Real_Time.Time_Span;

      function Digits_Of (Value : Long_Long_Integer) return String is
         Text : constant String := Long_Long_Integer'Image (abs Value);
      begin
         return Text (Text'First + 1 .. Text'Last);
      end Digits_Of;
   begin
      for Ch of Image loop
         if Ch in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' then
            Last := Last + 1;
            Kept (Last) := Ch;
         end if;
      end loop;
      Ada.Real_Time.Split (Ada.Real_Time.Clock, Seconds, Fraction);
      return Kept (Integer'Max (1, Last - 23) .. Last)
        & "-" & Digits_Of (Long_Long_Integer (Seconds))
        & "-" & Digits_Of
          (Long_Long_Integer
             (Ada.Real_Time.To_Duration (Fraction) * 1_000_000_000));
   end Writer_Token;

   --  Takes away the temporary file of a write that could not finish, as on
   --  a full disk, where it would keep the room it took.  Once renamed into
   --  place there is none, and nothing is done.
   procedure Remove_Unfinished (Tmp : String) is
   begin
      if Ada.Directories.Exists (Tmp) then
         Ada.Directories.Delete_File (Tmp);
      end if;
   exception
      when others =>
         null;
   end Remove_Unfinished;

   protected type Reentrant_Mutation_Gate is
      entry Acquire_Free
        (Caller : Ada.Task_Identification.Task_Id; Operation : String);
      procedure Acquire_Reentrant (Caller : Ada.Task_Identification.Task_Id);
      procedure Release (Caller : Ada.Task_Identification.Task_Id);
      function Is_Owner
        (Caller : Ada.Task_Identification.Task_Id) return Boolean;
      --  What holds the gate and since when, for a waiter that gives up.
      function Holder return String;
      function Held_Since return Ada.Real_Time.Time;
   private
      Busy : Boolean := False;
      Owner : Ada.Task_Identification.Task_Id :=
        Ada.Task_Identification.Null_Task_Id;
      Depth : Natural := 0;
      Holder_Operation : Unbounded_String;
      Since : Ada.Real_Time.Time := Ada.Real_Time.Time_First;
   end Reentrant_Mutation_Gate;

   protected body Reentrant_Mutation_Gate is
      entry Acquire_Free
        (Caller : Ada.Task_Identification.Task_Id; Operation : String)
        when not Busy is
      begin
         if Dasyure_FS_Helpers.Mutex_Can_Acquire_Free (Busy) then
            Busy := True;
            Owner := Caller;
            Depth := Dasyure_FS_Helpers.Mutex_Depth_After_Free_Acquire;
            Holder_Operation := To_Unbounded_String (Operation);
            Since := Ada.Real_Time.Clock;
         end if;
      end Acquire_Free;

      procedure Acquire_Reentrant
        (Caller : Ada.Task_Identification.Task_Id) is
      begin
         if Dasyure_FS_Helpers.Mutex_Can_Acquire_Reentrant
           (Busy, Owner = Caller)
           and then Depth < Natural'Last
         then
            Depth :=
              Dasyure_FS_Helpers.Mutex_Depth_After_Reentrant_Acquire
                (Depth);
         end if;
      end Acquire_Reentrant;

      procedure Release (Caller : Ada.Task_Identification.Task_Id) is
      begin
         if Dasyure_FS_Helpers.Mutex_Can_Release (Depth, Owner = Caller)
         then
            declare
               New_Depth : constant Natural :=
                 Dasyure_FS_Helpers.Mutex_Depth_After_Release
                   (Depth, True);
               New_Busy : constant Boolean :=
                 Dasyure_FS_Helpers.Mutex_Busy_After_Release
                   (Busy, Depth, True);
            begin
               Depth := New_Depth;
               Busy := New_Busy;
            end;

            if not Busy then
               Busy := False;
               Owner := Ada.Task_Identification.Null_Task_Id;
            end if;
         end if;
      end Release;

      function Is_Owner
        (Caller : Ada.Task_Identification.Task_Id) return Boolean is
      begin
         return Busy and then Owner = Caller;
      end Is_Owner;

      function Holder return String is
        (if Busy then To_String (Holder_Operation) else "none");

      function Held_Since return Ada.Real_Time.Time is (Since);
   end Reentrant_Mutation_Gate;

   Keystore_Gate : Reentrant_Mutation_Gate;

   --  Storage mutations are serialised per path, not process-wide.  What
   --  needs it is a read-modify-write of one file (Append_Line_Under,
   --  Delete_Line_Under, a profile saved from what was read) against
   --  another write of the same file.  One gate for every path, held
   --  across mkdir, write, fsync and rename on NFS, made one slow or hung
   --  call stop every other write of every task; the spool's moves wait
   --  on it through their delivery receipts.  The table below is only
   --  touched to take or give back a path, never across a filesystem
   --  call; the path is what is held across it.
   type Path_Hold is record
      Owner     : Ada.Task_Identification.Task_Id;
      Depth     : Positive;
      Operation : Unbounded_String;
      Since     : Ada.Real_Time.Time;
   end record;

   package Path_Hold_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => Path_Hold,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   protected Path_Locks is
      --  Takes Path for Caller when it is free or Caller's already.
      procedure Try_Take
        (Path      : String;
         Caller    : Ada.Task_Identification.Task_Id;
         Operation : String;
         Taken     : out Boolean);
      procedure Give_Back
        (Path   : String;
         Caller : Ada.Task_Identification.Task_Id);
      function Holder (Path : String) return String;
      function Held_Since (Path : String) return Ada.Real_Time.Time;
   private
      Held : Path_Hold_Maps.Map;
   end Path_Locks;

   protected body Path_Locks is
      procedure Try_Take
        (Path      : String;
         Caller    : Ada.Task_Identification.Task_Id;
         Operation : String;
         Taken     : out Boolean)
      is
         Cursor : constant Path_Hold_Maps.Cursor := Held.Find (Path);
      begin
         if not Path_Hold_Maps.Has_Element (Cursor) then
            Held.Insert
              (Path,
               (Owner     => Caller,
                Depth     => 1,
                Operation => To_Unbounded_String (Operation),
                Since     => Ada.Real_Time.Clock));
            Taken := True;
         elsif Path_Hold_Maps.Element (Cursor).Owner = Caller
           and then Path_Hold_Maps.Element (Cursor).Depth < Positive'Last
         then
            declare
               Hold : Path_Hold := Path_Hold_Maps.Element (Cursor);
            begin
               Hold.Depth := Hold.Depth + 1;
               Held.Replace_Element (Cursor, Hold);
            end;
            Taken := True;
         else
            Taken := False;
         end if;
      end Try_Take;

      procedure Give_Back
        (Path   : String;
         Caller : Ada.Task_Identification.Task_Id)
      is
         Cursor : Path_Hold_Maps.Cursor := Held.Find (Path);
      begin
         if Path_Hold_Maps.Has_Element (Cursor)
           and then Path_Hold_Maps.Element (Cursor).Owner = Caller
         then
            if Path_Hold_Maps.Element (Cursor).Depth = 1 then
               Held.Delete (Cursor);
            else
               declare
                  Hold : Path_Hold := Path_Hold_Maps.Element (Cursor);
               begin
                  Hold.Depth := Hold.Depth - 1;
                  Held.Replace_Element (Cursor, Hold);
               end;
            end if;
         end if;
      end Give_Back;

      function Holder (Path : String) return String is
        (if Held.Contains (Path)
         then To_String (Held.Element (Path).Operation) else "none");

      function Held_Since (Path : String) return Ada.Real_Time.Time is
        (if Held.Contains (Path) then Held.Element (Path).Since
         else Ada.Real_Time.Time_First);
   end Path_Locks;

   --  How often a writer looks again at a path another task holds.
   Path_Wait_Poll : constant Duration := 0.002;

   --  Target: the file waited for; "" for the keystore, which is one gate.
   procedure Log_Mutex_Timeout
     (Context   : String;
      Target    : String;
      Holder    : String;
      Since     : Ada.Real_Time.Time;
      Operation : String;
      Timeout   : Duration;
      Attempt   : Positive;
      Line      : Natural;
      Site      : String)
   is
      use type Ada.Real_Time.Time;
      Retry : constant Boolean :=
        Dasyure_FS_Helpers.Retry_After_Failure
          (Attempt, IO_Attempts);
      --  Time_First when nobody holds it: never subtracted then.
      Held : constant String :=
        (if Holder = "none" then "0"
         else Duration'Image
           (Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Since)));
      Extra : constant String :=
        Dasyure_Log.Field ("operation", Operation)
        & (if Target = "" then "" else Dasyure_Log.Field ("target", Target))
        & Dasyure_Log.Field ("held-by", Holder)
        & Dasyure_Log.Field ("held-seconds", Held)
        & Dasyure_Log.Field ("timeout_seconds", Duration'Image (Timeout))
        & Dasyure_Log.Field ("attempt", Attempt)
        & Dasyure_Log.Field ("max-attempts", IO_Attempts)
        & Dasyure_Log.Field ("retry", (if Retry then "true" else "false"));
   begin
      if Retry then
         Dasyure_Log.Debug_XULF
           (Context => Context,
            Event   => "acquire-timeout",
            Reason  => "timeout",
            File    => "src/helpers/dasyure_fs.adb",
            Line    => Line,
            Site    => Site,
            Extra   => Extra,
            Required_Fields =>
              "operation,timeout_seconds,attempt,max-attempts,retry");
      else
         Dasyure_Log.Error_XULF
           (Context => Context,
            Event   => "acquire-timeout",
            Reason  => "timeout",
            File    => "src/helpers/dasyure_fs.adb",
            Line    => Line,
            Site    => Site,
            Extra   => Extra,
            Required_Fields =>
              "operation,timeout_seconds,attempt,max-attempts,retry");
      end if;
   end Log_Mutex_Timeout;

   function Try_Acquire
     (Path      : String;
      Operation : String := "filesystem-mutation";
      Timeout   : Duration := Mutex_Timeout) return Boolean
   is
      use type Ada.Real_Time.Time;
      Caller : constant Ada.Task_Identification.Task_Id :=
        Ada.Task_Identification.Current_Task;
      Taken : Boolean;
   begin
      for Attempt in 1 .. IO_Attempts loop
         declare
            Deadline : constant Ada.Real_Time.Time :=
              Ada.Real_Time.Clock + Ada.Real_Time.To_Time_Span (Timeout);
         begin
            loop
               Path_Locks.Try_Take (Path, Caller, Operation, Taken);
               if Taken then
                  --  Test-only: a storage write that hangs holding its
                  --  path, as one on a stuck NFS server does.
                  Dasyure_Fault_Hang.Hang
                    (Dasyure_Fault_Hang.Storage_Write, Path);
                  return True;
               end if;
               exit when Ada.Real_Time.Clock >= Deadline;
               delay Path_Wait_Poll;
            end loop;
         end;
         Log_Mutex_Timeout
           (Context   => "fs.mutex",
            Target    => Path,
            Holder    => Path_Locks.Holder (Path),
            Since     => Path_Locks.Held_Since (Path),
            Operation => Operation,
            Timeout   => Timeout,
            Attempt   => Attempt,
            Line      => 120,
            Site      => "xulf-556ea9dd-b20c-4d48-97c9-8ea65374fed4");

         if Dasyure_FS_Helpers.Retry_After_Failure
           (Attempt, IO_Attempts)
         then
            delay IO_Retry_Delay;
         end if;
      end loop;

      return False;
   end Try_Acquire;

   procedure Acquire
     (Path      : String;
      Operation : String := "filesystem-mutation") is
   begin
      if not Try_Acquire (Path, Operation => Operation) then
         raise Program_Error with "filesystem mutex acquire timeout";
      end if;
   end Acquire;

   procedure Release (Path : String) is
      Caller : constant Ada.Task_Identification.Task_Id :=
        Ada.Task_Identification.Current_Task;
   begin
      Path_Locks.Give_Back (Path, Caller);
   end Release;

   --  A rename touches two names: both are taken, in one order for every
   --  task, and given back together.
   function Try_Acquire_Pair
     (First, Second : String;
      Operation     : String) return Boolean
   is
      Low  : constant String := (if First <= Second then First else Second);
      High : constant String := (if First <= Second then Second else First);
   begin
      if not Try_Acquire (Low, Operation => Operation) then
         return False;
      elsif not Try_Acquire (High, Operation => Operation) then
         Release (Low);
         return False;
      end if;
      return True;
   end Try_Acquire_Pair;

   procedure Release_Pair (First, Second : String) is
   begin
      Release (First);
      Release (Second);
   end Release_Pair;

   function Try_Acquire_Keystore
     (Operation : String := "keystore-mutation";
      Timeout   : Duration := Keystore_Mutex_Timeout) return Boolean
   is
      Caller : constant Ada.Task_Identification.Task_Id :=
        Ada.Task_Identification.Current_Task;
   begin
      if Keystore_Gate.Is_Owner (Caller) then
         Keystore_Gate.Acquire_Reentrant (Caller);
         return True;
      end if;

      for Attempt in 1 .. IO_Attempts loop
         select
            Keystore_Gate.Acquire_Free (Caller, Operation);
            return True;
         or
            delay Timeout;
            Log_Mutex_Timeout
              (Context   => "fs.keystore-mutex",
               Target    => "",
               Holder    => Keystore_Gate.Holder,
               Since     => Keystore_Gate.Held_Since,
               Operation => Operation,
               Timeout   => Timeout,
               Attempt   => Attempt,
               Line      => 292,
               Site      => "xulf-d8a6d61c-af5a-44bc-b974-aa3f98ab66ca");
         end select;

         if Dasyure_FS_Helpers.Retry_After_Failure
           (Attempt, IO_Attempts)
         then
            delay IO_Retry_Delay;
         end if;
      end loop;
      return False;
   end Try_Acquire_Keystore;

   procedure Acquire_Keystore
     (Operation : String := "keystore-mutation") is
   begin
      if not Try_Acquire_Keystore (Operation => Operation) then
         raise Program_Error with "keystore mutex acquire timeout";
      end if;
   end Acquire_Keystore;

   procedure Release_Keystore is
      Caller : constant Ada.Task_Identification.Task_Id :=
        Ada.Task_Identification.Current_Task;
   begin
      Keystore_Gate.Release (Caller);
   end Release_Keystore;

   function Path_Allowed (Root, Path : String) return Boolean is
   begin
      return Dasyure_FS_Helpers.Path_Within_Root (Root, Path);
   end Path_Allowed;

   function Spool_Path_Allowed (Root, Path : String) return Boolean is
      Spool_Root : constant String := Ada.Directories.Compose (Root, "spool");
   begin
      return Path_Allowed (Spool_Root, Path);
   end Spool_Path_Allowed;

   function Spool_V2_Path_Allowed (Root, Path : String) return Boolean is
      Spool_Root : constant String :=
        Ada.Directories.Compose (Root, "spool");
   begin
      return Path_Allowed (Spool_Root, Path);
   end Spool_V2_Path_Allowed;

   procedure Log_Deny
     (Operation : String;
      Root      : String;
      Path      : String)
   is
   begin
      Dasyure_Log.Error_XULF
        (Context => "fs.guard",
         Event   => "deny",
         Reason  => "path-outside-root",
         File    => "src/helpers/dasyure_fs.adb",
         Line    => 179,
         Site    => "xulf-cf92f02c-55b8-4f42-a0e8-02d448fb6465",
         Extra   =>
           Dasyure_Log.Field ("operation", Operation)
           & Dasyure_Log.Field ("root", Root)
           & Dasyure_Log.Field ("file-path", Path),
         Required_Fields => "operation,root,file-path");
   end Log_Deny;

   function Check_Path
     (Operation : String;
      Root      : String;
      Path      : String) return Boolean
   is
   begin
      if Path_Allowed (Root, Path) then
         return True;
      end if;

      Log_Deny (Operation, Root, Path);
      return False;
   end Check_Path;

   function Check_Pair
     (Operation : String;
      Root      : String;
      Source    : String;
      Target    : String) return Boolean
   is
   begin
      return Check_Path (Operation & "-source", Root, Source)
        and then Check_Path (Operation & "-target", Root, Target);
   end Check_Pair;

   function Parent_Root (Path : String) return String is
   begin
      if Path = "" then
         return "";
      end if;

      return Ada.Directories.Containing_Directory (Path);
   exception
      when others =>
         return "";
   end Parent_Root;

   function Exists (Path : String) return Boolean is
   begin
      return Exists_Under (Parent_Root (Path), Path);
   end Exists;

   function Touch_File_Under (Root, Path : String) return Boolean is
      Locked : Boolean := False;
   begin
      if not Check_Path ("touch-file", Root, Path) then
         return False;
      end if;

      for Attempt in 1 .. IO_Attempts loop
         begin
            if not Try_Acquire (Path, Operation => "touch-file") then
               raise Program_Error with "filesystem mutex acquire timeout";
            end if;
            Locked := True;

            declare
               C_Path : C_Strings.chars_ptr := C_Strings.New_String (Path);
               Result : C.int;
            begin
               Result := C_Utime (C_Path, System.Null_Address);
               if Result /= 0 then
                  raise Ada.Directories.Use_Error with "utime failed";
               end if;

               C_Strings.Free (C_Path);
               Release (Path);
               Locked := False;
               return True;
            exception
               when others =>
                  if C_Path /= C_Strings.Null_Ptr then
                     C_Strings.Free (C_Path);
                  end if;
                  raise;
            end;
         exception
            when Error : others =>
               if Locked then
                  Release (Path);
                  Locked := False;
               end if;
               -- Root is logged instead of Path because token filenames can
               -- themselves be credentials and must never enter diagnostics.
               Log_Retry
                 ("touch-file", Root, Attempt,
                  Ada.Exceptions.Exception_Name (Error));
               if Attempt < IO_Attempts then
                  delay IO_Retry_Delay;
               end if;
         end;
      end loop;

      return False;
   end Touch_File_Under;

   function Modification_Time (Path : String) return Ada.Calendar.Time is
   begin
      if not Check_Path ("modification-time", Parent_Root (Path), Path) then
         raise Ada.Directories.Name_Error with "path outside filesystem root";
      end if;

      for Attempt in 1 .. IO_Attempts loop
         begin
            return Ada.Directories.Modification_Time (Path);
         exception
            when Error : others =>
               Log_Retry
                 ("modification-time", Path, Attempt,
                  Ada.Exceptions.Exception_Name (Error));
               if Attempt = IO_Attempts then
                  raise;
               end if;
               delay IO_Retry_Delay;
         end;
      end loop;

      raise Program_Error with "unreachable modification-time retry state";
   end Modification_Time;

   function Served_Size (Path : String) return Natural is
      use type Ada.Directories.File_Size;
      Bytes : Ada.Directories.File_Size;
   begin
      Bytes := Size (Path);
      return (if Bytes > Ada.Directories.File_Size (Natural'Last)
              then Natural'Last else Natural (Bytes));
   exception
      when others =>
         return 0;
   end Served_Size;

   function Size (Path : String) return Ada.Directories.File_Size is
   begin
      if not Check_Path ("size", Parent_Root (Path), Path) then
         raise Ada.Directories.Name_Error with "path outside filesystem root";
      end if;

      for Attempt in 1 .. IO_Attempts loop
         begin
            return Ada.Directories.Size (Path);
         exception
            when Error : others =>
               Log_Retry
                 ("size", Path, Attempt, Ada.Exceptions.Exception_Name (Error));
               if Attempt = IO_Attempts then
                  raise;
               end if;
               delay IO_Retry_Delay;
         end;
      end loop;

      raise Program_Error with "unreachable size retry state";
   end Size;

   procedure Create_Path (Path : String) is
      Locked : Boolean := False;
   begin
      if not Check_Path ("create-path", Parent_Root (Path), Path) then
         raise Ada.Directories.Name_Error with "path outside filesystem root";
      end if;

      for Attempt in 1 .. IO_Attempts loop
         begin
            if not Try_Acquire (Path, Operation => "create-path") then
               raise Program_Error with "filesystem mutex acquire timeout";
            end if;
            Locked := True;
            Ada.Directories.Create_Path (Path);
            Release (Path);
            Locked := False;
            return;
         exception
            when Error : others =>
               if Locked then
                  Release (Path);
                  Locked := False;
               end if;
               Log_Retry
                 ("create-path", Path, Attempt,
                  Ada.Exceptions.Exception_Name (Error));
               if Attempt = IO_Attempts then
                  raise;
               end if;
               delay IO_Retry_Delay;
         end;
      end loop;
   end Create_Path;

   procedure Delete_File (Path : String) is
      Locked : Boolean := False;
   begin
      if not Check_Path ("delete-file", Parent_Root (Path), Path) then
         raise Ada.Directories.Name_Error with "path outside filesystem root";
      end if;

      for Attempt in 1 .. IO_Attempts loop
         begin
            if not Try_Acquire (Path, Operation => "delete-file") then
               raise Program_Error with "filesystem mutex acquire timeout";
            end if;
            Locked := True;
            Ada.Directories.Delete_File (Path);
            Release (Path);
            Locked := False;
            return;
         exception
            when Error : others =>
               if Locked then
                  Release (Path);
                  Locked := False;
               end if;
               Log_Retry
                 ("delete-file", Path, Attempt,
                  Ada.Exceptions.Exception_Name (Error));
               if Attempt = IO_Attempts then
                  raise;
               end if;
               delay IO_Retry_Delay;
         end;
      end loop;
   end Delete_File;

   procedure Delete_Directory (Path : String) is
      Locked : Boolean := False;
   begin
      if not Check_Path ("delete-directory", Parent_Root (Path), Path) then
         raise Ada.Directories.Name_Error with "path outside filesystem root";
      end if;

      for Attempt in 1 .. IO_Attempts loop
         begin
            if not Try_Acquire (Path, Operation => "delete-directory") then
               raise Program_Error with "filesystem mutex acquire timeout";
            end if;
            Locked := True;
            Ada.Directories.Delete_Directory (Path);
            Release (Path);
            Locked := False;
            return;
         exception
            when Error : others =>
               if Locked then
                  Release (Path);
                  Locked := False;
               end if;
               Log_Retry
                 ("delete-directory", Path, Attempt,
                  Ada.Exceptions.Exception_Name (Error));
               if Attempt = IO_Attempts then
                  raise;
               end if;
               delay IO_Retry_Delay;
         end;
      end loop;
   end Delete_Directory;


   procedure Rename (Source, Target : String) is
      Locked : Boolean := False;
   begin
      if not Check_Path ("rename-source", Parent_Root (Source), Source)
        or else not Check_Path ("rename-target", Parent_Root (Target), Target)
      then
         raise Ada.Directories.Name_Error with "path outside filesystem root";
      end if;

      for Attempt in 1 .. IO_Attempts loop
         begin
            if not Try_Acquire_Pair (Source, Target, "rename") then
               raise Program_Error with "filesystem mutex acquire timeout";
            end if;
            Locked := True;
            Ada.Directories.Rename (Source, Target);
            Release_Pair (Source, Target);
            Locked := False;
            return;
         exception
            when Error : others =>
               if Locked then
                  Release_Pair (Source, Target);
                  Locked := False;
               end if;
               Log_Retry
                 ("rename", Source, Attempt,
                  Ada.Exceptions.Exception_Name (Error));
               if Attempt = IO_Attempts then
                  raise;
               end if;
               delay IO_Retry_Delay;
         end;
      end loop;
   end Rename;

   procedure Copy_File (Source, Target : String) is
      Locked : Boolean := False;
   begin
      if not Check_Path ("copy-source", Parent_Root (Source), Source)
        or else not Check_Path ("copy-target", Parent_Root (Target), Target)
      then
         raise Ada.Directories.Name_Error with "path outside filesystem root";
      end if;

      for Attempt in 1 .. IO_Attempts loop
         begin
            if not Try_Acquire_Pair (Source, Target, "copy-file") then
               raise Program_Error with "filesystem mutex acquire timeout";
            end if;
            Locked := True;
            Ada.Directories.Copy_File (Source, Target);
            Release_Pair (Source, Target);
            Locked := False;
            return;
         exception
            when Error : others =>
               if Locked then
                  Release_Pair (Source, Target);
                  Locked := False;
               end if;
               Log_Retry
                 ("copy-file", Source, Attempt,
                  Ada.Exceptions.Exception_Name (Error));
               if Attempt = IO_Attempts then
                  raise;
               end if;
               delay IO_Retry_Delay;
         end;
      end loop;
   end Copy_File;

   procedure Start_Search
     (Search    : in out Search_Type;
      Directory : String;
      Pattern   : String;
      Filter    : Ada.Directories.Filter_Type := [others => True])
   is
   begin
      if Dasyure_FS_Helpers.Search_Needs_End (Search.State) then
         End_Search (Search);
      end if;

      if not Dasyure_FS_Helpers.Search_Can_Start (Search.State)
        or else not Check_Path ("start-search", Directory, Directory)
      then
         return;
      end if;

      for Attempt in 1 .. IO_Attempts loop
         begin
            Ada.Directories.Start_Search
              (Search.Native, Directory, Pattern, Filter);
            Search.State := Dasyure_FS_Helpers.Search_State_After_Start;
            Search.Directory := To_Unbounded_String (Directory);
            return;
         exception
            when Error : others =>
               Search.State := Dasyure_FS_Helpers.Search_State_After_End;
               Log_Retry
                 ("start-search", Directory, Attempt,
                  Ada.Exceptions.Exception_Name (Error));
               if Attempt = IO_Attempts then
                  raise;
               end if;
               delay IO_Retry_Delay;
         end;
      end loop;
   end Start_Search;

   function More_Entries (Search : Search_Type) return Boolean is
   begin
      return Dasyure_FS_Helpers.Search_Can_Read (Search.State)
        and then Ada.Directories.More_Entries (Search.Native);
   exception
      when Error : others =>
         Log_Retry
           ("more-entries", To_String (Search.Directory), 1,
            Ada.Exceptions.Exception_Name (Error));
         raise;
   end More_Entries;

   procedure Get_Next_Entry
     (Search          : in out Search_Type;
      Directory_Entry : out Directory_Entry_Type) is
   begin
      if not Dasyure_FS_Helpers.Search_Can_Read (Search.State) then
         raise Program_Error with "inactive filesystem search";
      end if;

      Ada.Directories.Get_Next_Entry (Search.Native, Directory_Entry);
   exception
      when Error : others =>
         Log_Retry
           ("get-next-entry", To_String (Search.Directory), 1,
            Ada.Exceptions.Exception_Name (Error));
         raise;
   end Get_Next_Entry;

   procedure End_Search (Search : in out Search_Type) is
   begin
      if Dasyure_FS_Helpers.Search_Needs_End (Search.State) then
         begin
            Ada.Directories.End_Search (Search.Native);
         exception
            when Error : others =>
               Log_Retry
                 ("end-search", To_String (Search.Directory), 1,
                  Ada.Exceptions.Exception_Name (Error));
         end;
      end if;

      Search.State := Dasyure_FS_Helpers.Search_State_After_End;
      Search.Directory := Null_Unbounded_String;
   end End_Search;

   overriding procedure Finalize (Search : in out Search_Type) is
   begin
      End_Search (Search);
   end Finalize;

   function Probe_Path_Under
     (Root, Path : String) return Path_Probe_Status
   is
      Native_Path : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Result      : C.int;
      Error       : Integer := 0;
      Classified  : Path_Probe_Status := Probe_Indeterminate;
   begin
      if not Check_Path ("exists", Root, Path) then
         Log_Retry ("probe-invalid-path", Path, 1, "invalid-rooted-path");
         return Probe_Indeterminate;
      end if;

      for Attempt in 1 .. IO_Attempts loop
         begin
            Native_Path := C_Strings.New_String (Path);
            Result := C_Access (Native_Path, File_Exists_Mode);
            Error := (if Result = 0 then 0 else GNAT.OS_Lib.Errno);
            C_Strings.Free (Native_Path);
            Native_Path := C_Strings.Null_Ptr;
            Classified := Dasyure_FS_Helpers.Classify_Path_Probe
              (Succeeded => Result = 0,
               Error     => Error);
            if Dasyure_FS_Helpers.Probe_Is_Definitive (Classified) then
               return Classified;
            end if;

            Log_Retry
              ((if Dasyure_FS_Helpers.Retry_After_Failure
                      (Attempt, IO_Attempts)
                then "probe-indeterminate"
                else "probe-indeterminate-failed"),
               Path, Attempt, "errno=" & Integer'Image (Error));
            if Dasyure_FS_Helpers.Retry_After_Failure
              (Attempt, IO_Attempts)
            then
               delay IO_Retry_Delay;
            else
               return Probe_Indeterminate;
            end if;
         exception
            when Error : others =>
               if Native_Path /= C_Strings.Null_Ptr then
                  C_Strings.Free (Native_Path);
                  Native_Path := C_Strings.Null_Ptr;
               end if;
               Log_Retry
                 ((if Dasyure_FS_Helpers.Retry_After_Failure
                         (Attempt, IO_Attempts)
                   then "probe-exception"
                   else "probe-exception-failed"),
                  Path, Attempt, Ada.Exceptions.Exception_Name (Error));
               if Dasyure_FS_Helpers.Retry_After_Failure
                 (Attempt, IO_Attempts)
               then
                  delay IO_Retry_Delay;
               else
                  return Probe_Indeterminate;
               end if;
         end;
      end loop;

      return Probe_Indeterminate;
   end Probe_Path_Under;

   function Exists_Under (Root, Path : String) return Boolean is
   begin
      return Probe_Path_Under (Root, Path) = Probe_Present;
   end Exists_Under;

   procedure Map_Immediate_Subdirectories_Under
     (Root    : String;
      Process : not null access procedure (Path : String))
   is
      Completed : constant Boolean :=
        Scan_Immediate_Subdirectories_Under (Root, Process);
      pragma Unreferenced (Completed);
   begin
      null;
   end Map_Immediate_Subdirectories_Under;

   package Name_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   --  The names in Root, as readdir gives them.  Ada.Directories reads
   --  an entry's kind and, apart, its time; an entry renamed away in
   --  between -- a spool's tmp file is, all the time -- failed the whole
   --  listing with Name_Error.  Here only names are read, and each kind
   --  after.  Raises when Root cannot be read.
   function Read_Names (Root : String) return Name_Vectors.Vector is
      Dir    : GNAT.Directory_Operations.Dir_Type;
      Buffer : String (1 .. 1024);
      Last   : Natural;
      Names  : Name_Vectors.Vector;
   begin
      Dasyure_FS_Test_Hooks.Stall
        (Dasyure_FS_Test_Hooks.Stall_Listing, Root);
      GNAT.Directory_Operations.Open (Dir, Root);
      begin
         loop
            GNAT.Directory_Operations.Read (Dir, Buffer, Last);
            exit when Last = 0;
            if Buffer (1 .. Last) /= "." and then Buffer (1 .. Last) /= ".." then
               Names.Append (Buffer (1 .. Last));
            end if;
         end loop;
      exception
         when others =>
            GNAT.Directory_Operations.Close (Dir);
            raise;
      end;
      GNAT.Directory_Operations.Close (Dir);
      return Names;
   end Read_Names;

   --  The kind of Path now.  Gone is True when it was removed or renamed
   --  since its name was read: it is not there, and is no failure.
   procedure Read_Kind
     (Path : String;
      Kind : out Filesystem_Entry_Kind;
      Gone : out Boolean) is
   begin
      Gone := False;
      if GNAT.OS_Lib.Is_Directory (Path) then
         Kind := Dasyure_FS_Helpers.Entry_Directory;
      elsif GNAT.OS_Lib.Is_Regular_File (Path) then
         Kind := Dasyure_FS_Helpers.Entry_Ordinary_File;
      else
         Kind := Dasyure_FS_Helpers.Entry_Special_File;
         Gone := not GNAT.OS_Lib.Is_Symbolic_Link (Path)
           and then not Ada.Directories.Exists (Path);
      end if;
   end Read_Kind;

   --  Holds the storage lock for one unlink at a time, never for the whole
   --  tree: thirty thousand files removed under one hold made every other
   --  write wait past its timeout.  Children go before their folder; an
   --  entry removed by someone else meanwhile is already gone.
   procedure Delete_Tree (Path : String) is
      procedure Remove_Entry (Entry_Path : String; Is_Directory : Boolean) is
      begin
         if not Try_Acquire (Entry_Path, Operation => "delete-tree") then
            raise Program_Error with "filesystem mutex acquire timeout";
         end if;
         begin
            if Is_Directory then
               Ada.Directories.Delete_Directory (Entry_Path);
            elsif not GNAT.OS_Lib.Is_Regular_File (Entry_Path)
              and then not GNAT.OS_Lib.Is_Symbolic_Link (Entry_Path)
              and then not Ada.Directories.Exists (Entry_Path)
            then
               null;
            else
               declare
                  Unlinked : Boolean;
               begin
                  GNAT.OS_Lib.Delete_File (Entry_Path, Unlinked);
                  if not Unlinked and then GNAT.OS_Lib.Is_Regular_File (Entry_Path) then
                     raise Ada.Directories.Use_Error with "unlink failed";
                  end if;
               end;
            end if;
            Release (Entry_Path);
         exception
            when others =>
               Release (Entry_Path);
               raise;
         end;
      end Remove_Entry;

      procedure Walk (Folder : String) is
      begin
         for Name of Read_Names (Folder) loop
            declare
               Child : constant String := Ada.Directories.Compose (Folder, Name);
               Kind  : Filesystem_Entry_Kind;
               Gone  : Boolean;
            begin
               Read_Kind (Child, Kind, Gone);
               if Gone then
                  null;
               elsif Kind = Dasyure_FS_Helpers.Entry_Directory
                 and then not GNAT.OS_Lib.Is_Symbolic_Link (Child)
               then
                  Walk (Child);
               else
                  Remove_Entry (Child, Is_Directory => False);
               end if;
            end;
         end loop;
         Remove_Entry (Folder, Is_Directory => True);
      end Walk;
   begin
      if not Check_Path ("delete-tree", Parent_Root (Path), Path) then
         raise Ada.Directories.Name_Error with "path outside filesystem root";
      elsif not GNAT.OS_Lib.Is_Directory (Path) then
         raise Ada.Directories.Name_Error with "not a directory: " & Path;
      end if;

      for Attempt in 1 .. IO_Attempts loop
         begin
            if GNAT.OS_Lib.Is_Directory (Path) then
               Walk (Path);
            end if;
            return;
         exception
            when Error : others =>
               Log_Retry
                 ("delete-tree", Path, Attempt,
                  Ada.Exceptions.Exception_Name (Error));
               if Attempt = IO_Attempts then
                  raise;
               end if;
               delay IO_Retry_Delay;
         end;
      end loop;
   end Delete_Tree;

   function Scan_Names_Under
     (Root    : String;
      Process : not null access procedure (Name : String)) return Boolean
   is
   begin
      if not Check_Path ("list-names", Root, Root) then
         return False;
      end if;
      for Name of Read_Names (Root) loop
         Process (Name);
      end loop;
      return True;
   exception
      when Error : others =>
         Log_Retry
           ("list-names-failed", Root, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Scan_Names_Under;

   function Scan_Immediate_Subdirectories_Under
     (Root    : String;
      Process : not null access procedure (Path : String)) return Boolean
   is
   begin
      if not Check_Path ("list-directories", Root, Root) then
         return False;
      end if;

      for Name of Read_Names (Root) loop
         declare
            Path : constant String := Ada.Directories.Compose (Root, Name);
            Kind : Filesystem_Entry_Kind;
            Gone : Boolean;
         begin
            Read_Kind (Path, Kind, Gone);
            if not Gone and then Kind = Dasyure_FS_Helpers.Entry_Directory then
               Process (Path);
            end if;
         end;
      end loop;
      return True;
   exception
      when Error : others =>
         Log_Retry
           ("list-directories-failed", Root, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Scan_Immediate_Subdirectories_Under;

   function Scan_Immediate_Entries_Under
     (Root    : String;
      Process : not null access procedure
        (Path : String; Name : String; Kind : Filesystem_Entry_Kind))
      return Boolean
   is
      function Folder_Exists (Path : String) return Boolean is
      begin
         return Ada.Directories.Exists (Path);
      exception
         when others =>
            return True;
      end Folder_Exists;
   begin
      if not Check_Path ("list-entries", Root, Root) then
         return False;
      end if;

      for Name of Read_Names (Root) loop
         if not Dasyure_FS_Helpers.Is_Safe_Immediate_Entry_Name (Name) then
            Dasyure_Log.Warn_XULF
              (Context => "fs.io",
               Event   => "list-entries-failed",
               Reason  => "unsafe-entry-name",
               File    => "src/helpers/dasyure_fs.adb",
               Line    => 1040,
               Site    => "xulf-5b1e7c3a-9d24-4f6b-8a0e-2c7d9f13b648",
               Extra   =>
                 Dasyure_Log.Field ("folder", Root)
                 & Dasyure_Log.Field ("retry", "true"),
               Required_Fields => "folder,retry");
            return False;
         end if;

         declare
            Path : constant String := Ada.Directories.Compose (Root, Name);
            Kind : Filesystem_Entry_Kind;
            Gone : Boolean;
         begin
            if not Check_Path ("list-entry", Root, Path) then
               return False;
            end if;
            Read_Kind (Path, Kind, Gone);
            if not Gone then
               Process (Path, Name, Kind);
            end if;
         end;
      end loop;
      return True;
   exception
      when Error : others =>
         --  A folder that is not there is an answer, not a failure; any
         --  other cause is shown, so a listing cut short says why.
         if Folder_Exists (Root) then
            Dasyure_Log.Warn_XULF
              (Context => "fs.io",
               Event   => "list-entries-failed",
               Reason  => "io-error",
               File    => "src/helpers/dasyure_fs.adb",
               Line    => 1066,
               Site    => "xulf-8e4a2d6f-1c37-4b95-9f0a-6d2b8e5c7a14",
               Extra   =>
                 Dasyure_Log.Field ("folder", Root)
                 & Dasyure_Log.Field
                   ("error", Ada.Exceptions.Exception_Name (Error))
                 & Dasyure_Log.Field
                   ("message", Ada.Exceptions.Exception_Message (Error))
                 & Dasyure_Log.Field ("retry", "true"),
               Required_Fields => "folder,error,message,retry");
         else
            Log_Retry
              ("list-entries-failed", Root, 1,
               Ada.Exceptions.Exception_Name (Error));
         end if;
         return False;
   end Scan_Immediate_Entries_Under;

   procedure Map_Immediate_Files_Under
     (Root    : String;
      Process : not null access procedure (Path : String))
   is
      Completed : constant Boolean :=
        Scan_Immediate_Files_Under (Root, Process);
      pragma Unreferenced (Completed);
   begin
      null;
   end Map_Immediate_Files_Under;

   function Scan_Immediate_Files_Under
     (Root    : String;
      Process : not null access procedure (Path : String)) return Boolean
   is
   begin
      if not Check_Path ("list-files", Root, Root) then
         return False;
      end if;

      for Name of Read_Names (Root) loop
         declare
            Path : constant String := Ada.Directories.Compose (Root, Name);
            Kind : Filesystem_Entry_Kind;
            Gone : Boolean;
         begin
            Read_Kind (Path, Kind, Gone);
            if not Gone then
               case Dasyure_FS_Helpers.Classify_Immediate_Entry (Name, Kind) is
                  when Dasyure_FS_Helpers.Accept_Ordinary_File =>
                     if not Check_Path ("list-file-entry", Root, Path) then
                        return False;
                     end if;
                     Process (Path);
                  when Dasyure_FS_Helpers.Skip_Dot_Entry
                     | Dasyure_FS_Helpers.Skip_Non_File =>
                     null;
                  when Dasyure_FS_Helpers.Reject_Unsafe_Name =>
                     Dasyure_Log.Error_XULF
                       (Context => "fs.enumerator",
                        Event   => "entry-rejected",
                        Reason  => "unsafe-immediate-entry-name",
                        File    => "src/helpers/dasyure_fs.adb",
                        Line    => 965,
                        Site    => "xulf-553493af-4ae6-4bad-8820-13ec80cf4a14",
                        Extra   =>
                          Dasyure_Log.Field ("operation", "list-files")
                          & Dasyure_Log.Field ("root", Root)
                          & Dasyure_Log.Field ("entry-name", Name)
                          & Dasyure_Log.Field ("accepted", "false")
                          & Dasyure_Log.Field ("retry", "false"),
                        Required_Fields =>
                          "operation,root,entry-name,accepted,retry");
                     return False;
               end case;
            end if;
         end;
      end loop;
      return True;
   exception
      when Error : others =>
         Log_Retry
           ("list-files-failed", Root, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Scan_Immediate_Files_Under;

   function Create_Path_Under (Root, Path : String) return Boolean is
      Locked : Boolean := False;
   begin
      if not Check_Path ("create-path", Root, Path) then
         return False;
      end if;

      if not Try_Acquire (Path, Operation => "create-path") then
         return False;
      end if;
      Locked := True;
      Ada.Directories.Create_Path (Path);
      Release (Path);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if Locked then
            Release (Path);
         end if;
         Log_Retry ("create-path", Path, 1, Ada.Exceptions.Exception_Name (Error));
         return False;
   end Create_Path_Under;

   procedure Read_Exact_File_Under
     (Root       : String;
      Path       : String;
      Maximum    : Positive;
      Value      : out Unbounded_String;
      Status     : out Bounded_Read_Status)
   is
      package SIO renames Ada.Streams.Stream_IO;
      use type SIO.Count;
      File : SIO.File_Type;
   begin
      Value := Null_Unbounded_String;
      Status := Read_Failed;

      if not Check_Path ("read", Root, Path) then
         return;
      end if;

      for Attempt in 1 .. IO_Attempts loop
         declare
            Size : SIO.Count;
            Last : Ada.Streams.Stream_Element_Offset;
         begin
            Value := Null_Unbounded_String;
            -- Independent read cursors: GNAT's default rejects concurrent
            -- opens of the same pathname; shared=yes would share the cursor.
            SIO.Open (File, SIO.In_File, Path, Form => "shared=no");
            if not GNAT.OS_Lib.Is_Regular_File (Path) then
               SIO.Close (File);
               Status := Read_Failed;
               return;
            end if;
            Size := SIO.Size (File);

            if Size > SIO.Count (Maximum) then
               SIO.Close (File);
               Status := Read_Too_Large;
               return;
            end if;

            --  A slice at a time: a buffer the file's size lived on the
            --  task's stack, and a task keeps the pages its stack touched.
            if Size > 0 then
               declare
                  Chunk : constant := 65_536;
                  Buffer : Ada.Streams.Stream_Element_Array (1 .. Chunk);
                  Text : String (1 .. Chunk);
                  Left : SIO.Count := Size;
               begin
                  while Left > 0 loop
                     SIO.Read
                       (File,
                        Buffer
                          (1 .. Ada.Streams.Stream_Element_Offset
                                  (SIO.Count'Min (Left, Chunk))),
                        Last);
                     exit when Last < 1;
                     for Index in 1 .. Last loop
                        Text (Integer (Index)) :=
                          Character'Val (Integer (Buffer (Index)));
                     end loop;
                     Append (Value, Text (1 .. Integer (Last)));
                     Left := Left - SIO.Count (Last);
                  end loop;
               end;
            end if;

            if not SIO.End_Of_File (File) then
               SIO.Close (File);
               Value := Null_Unbounded_String;
               Status := Read_Too_Large;
               return;
            end if;

            SIO.Close (File);
            Status := Read_Succeeded;
            return;
         exception
            when Ada.IO_Exceptions.Name_Error =>
               if SIO.Is_Open (File) then
                  SIO.Close (File);
               end if;
               Value := Null_Unbounded_String;
               Status := Read_Not_Found;
               return;
            when Error : others =>
               if SIO.Is_Open (File) then
                  SIO.Close (File);
               end if;

               if Attempt = IO_Attempts then
                  Log_Retry
                    ("read-failed", Path, Attempt,
                     Ada.Exceptions.Exception_Name (Error));
                  return;
               end if;

               Log_Retry
                 ("read", Path, Attempt, Ada.Exceptions.Exception_Name (Error));
               delay IO_Retry_Delay;
         end;
      end loop;
   end Read_Exact_File_Under;

   procedure Read_Exact_File_Under
     (Root    : String;
      Path    : String;
      Value   : out Unbounded_String;
      Success : out Boolean)
   is
      Status : Bounded_Read_Status;
   begin
      Read_Exact_File_Under
        (Root, Path, Positive'Last, Value, Status);
      Success := Status = Read_Succeeded;
   end Read_Exact_File_Under;

   function Contains_Any_Under
     (Root, Path : String;
      Needles    : Needle_List;
      Readable   : out Boolean) return Boolean
   is
      package SIO renames Ada.Streams.Stream_IO;
      Chunk  : constant := 65_536;
      Longest : Natural := 0;
   begin
      Readable := False;
      for N of Needles loop
         Longest := Natural'Max (Longest, Length (N));
      end loop;
      if Longest = 0 or else Longest > Chunk
        or else not Check_Path ("read", Root, Path)
      then
         return False;
      end if;
      declare
         File   : SIO.File_Type;
         Buffer : Ada.Streams.Stream_Element_Array (1 .. Chunk);
         --  The tail of the slice before, so a needle across two slices
         --  is found: at most Longest - 1 characters, then the new slice.
         Window : String (1 .. Chunk + Longest);
         Kept   : Natural := 0;
         Last   : Ada.Streams.Stream_Element_Offset;
         Found  : Boolean := False;
      begin
         SIO.Open (File, SIO.In_File, Path, Form => "shared=no");
         loop
            SIO.Read (File, Buffer, Last);
            exit when Last < 1;
            for Index in 1 .. Last loop
               Window (Kept + Integer (Index)) :=
                 Character'Val (Integer (Buffer (Index)));
            end loop;
            declare
               Filled : constant Natural := Kept + Integer (Last);
            begin
               for N of Needles loop
                  if Length (N) > 0
                    and then Ada.Strings.Fixed.Index
                      (Window (1 .. Filled), To_String (N)) > 0
                  then
                     Found := True;
                  end if;
               end loop;
               exit when Found;
               Kept := Natural'Min (Longest - 1, Filled);
               Window (1 .. Kept) := Window (Filled - Kept + 1 .. Filled);
            end;
         end loop;
         SIO.Close (File);
         Readable := True;
         return Found;
      exception
         when SIO.Name_Error =>
            --  Gone since it was listed: nothing in it to find.
            Readable := True;
            return False;
         when others =>
            if SIO.Is_Open (File) then
               SIO.Close (File);
            end if;
            Readable := False;
            return False;
      end;
   end Contains_Any_Under;

   function Contains_Under
     (Root, Path : String;
      Needle     : String;
      Readable   : out Boolean) return Boolean is
     (Contains_Any_Under
        (Root, Path, (1 => To_Unbounded_String (Needle)), Readable));

   function Read_Raw_File_Under (Root, Path : String) return String is
      Value : Unbounded_String;
      Success : Boolean;
   begin
      Read_Exact_File_Under (Root, Path, Value, Success);
      return (if Success then To_String (Value) else "");
   end Read_Raw_File_Under;

   function Read_Raw_Prefix_Under
     (Root, Path : String;
      Maximum    : Positive) return String
   is
      package SIO renames Ada.Streams.Stream_IO;
   begin
      if not Check_Path ("read-prefix", Root, Path) then
         return "";
      end if;

      for Attempt in 1 .. IO_Attempts loop
         declare
            File   : SIO.File_Type;
            Buffer : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Maximum));
            Last   : Ada.Streams.Stream_Element_Offset;
         begin
            SIO.Open (File, SIO.In_File, Path, Form => "shared=no");
            SIO.Read (File, Buffer, Last);
            SIO.Close (File);

            if Last < Buffer'First then
               return "";
            end if;

            declare
               Result : String (1 .. Natural (Last));
            begin
               for Index in Result'Range loop
                  Result (Index) := Character'Val
                    (Buffer (Ada.Streams.Stream_Element_Offset (Index)));
               end loop;
               return Result;
            end;
         exception
            when Error : others =>
               if SIO.Is_Open (File) then
                  SIO.Close (File);
               end if;

               Log_Retry
                 ((if Dasyure_FS_Helpers.Retry_After_Failure
                         (Attempt, IO_Attempts)
                   then "read-prefix"
                   else "read-prefix-failed"),
                  Path, Attempt, Ada.Exceptions.Exception_Name (Error));
               if Dasyure_FS_Helpers.Retry_After_Failure
                 (Attempt, IO_Attempts)
               then
                  delay IO_Retry_Delay;
               else
                  return "";
               end if;
         end;
      end loop;

      return "";
   end Read_Raw_Prefix_Under;

   function Transform_Private_File_Under
     (Root, Path : String;
      Transform  : not null access function (Path : String) return Boolean)
      return Boolean
   is
   begin
      if not Check_Path ("transform-file", Root, Path) then
         return False;
      end if;
      return Transform (Path);
   exception
      when Error : others =>
         Log_Retry
           ("transform-file-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Transform_Private_File_Under;

   function Read_Text_File_Under (Root, Path : String) return String is
   begin
      return Read_Raw_File_Under (Root, Path);
   end Read_Text_File_Under;

   function Read_Text_File (Path : String) return String is
     (Read_Text_File_Under (Ada.Directories.Containing_Directory (Path), Path));

   function Write_Text_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := True) return Boolean
   is
      package SIO renames Ada.Streams.Stream_IO;
      Tmp : constant String := Dasyure_FS_Helpers.Temp_Path (Path, Writer_Token);
      File : SIO.File_Type;
      Locked : Boolean := False;
      Target_Existed : Boolean := False;
      Renamed : Boolean := False;
      Rename_Error : Integer := 0;
   begin
      if not Check_Pair ("write-text", Root, Tmp, Path) then
         return False;
      end if;

      if not Try_Acquire (Path, Operation => "write-text") then
         return False;
      end if;
      Locked := True;

      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      SIO.Create (File, SIO.Out_File, Tmp);

      if Value'Length > 0 then
         declare
            Buffer : Ada.Streams.Stream_Element_Array
              (1 .. 65_536);
            Buffer_Last : Ada.Streams.Stream_Element_Offset := 0;
         begin
            for Index in Value'Range loop
               Buffer_Last := Buffer_Last + 1;
               Buffer (Buffer_Last) :=
                   Ada.Streams.Stream_Element
                     (Character'Pos (Value (Index)));

               if Buffer_Last = Buffer'Last then
                  SIO.Write (File, Buffer);
                  Buffer_Last := 0;
               end if;
            end loop;

            if Buffer_Last > 0 then
               SIO.Write (File, Buffer (1 .. Buffer_Last));
            end if;
         end;
      end if;

      SIO.Close (File);

      Target_Existed := Ada.Directories.Exists (Path);
      if not Overwrite and then Target_Existed then
         Ada.Directories.Delete_File (Tmp);
         Release (Path);
         Locked := False;
         return False;
      end if;
      if Overwrite and then Target_Existed then
         declare
            Before : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
              Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                (Dasyure_FS_Helpers.Before_Rename,
                 Rename_Succeeded => False);
         begin
            pragma Assert
              (Before = Dasyure_FS_Helpers.Old_Target_Retained);
         end;
      end if;
      Renamed :=
        (if Overwrite
         then Atomic_Replace_Native (Tmp, Path)
         else Rename_No_Replace_Native (Tmp, Path, Rename_Error));
      if Overwrite and then Target_Existed then
         declare
            After : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
              Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                (Dasyure_FS_Helpers.After_Rename, Renamed);
         begin
            pragma Assert
              (After = Dasyure_FS_Helpers.Old_Target_Retained
               or else
               After = Dasyure_FS_Helpers.New_Target_Published);
         end;
      end if;
      if not Renamed then
         if Ada.Directories.Exists (Tmp) then
            Ada.Directories.Delete_File (Tmp);
         end if;
         Release (Path);
         Locked := False;
         Log_Retry
           ("write-text-rename-failed", Path, 1,
            Integer'Image (Rename_Error));
         return False;
      end if;
      Release (Path);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;

         Remove_Unfinished (Tmp);
         if Locked then
            Release (Path);
         end if;

         Log_Retry
           ("write-text-failed", Path, 1, Ada.Exceptions.Exception_Name (Error));
         return False;
   end Write_Text_File_Under;

   --  The bytes come one at a time from Byte (1 .. Length): from a String,
   --  or from an Unbounded_String read where it is, on the heap -- an
   --  uploaded file of megabytes turned into one String stayed on the HTTP
   --  task's secondary stack for good.
   generic
      Length : Natural;
      with function Byte (Index : Positive) return Character;
   function Write_Secret_Bytes_Under
     (Root      : String;
      Path      : String;
      Overwrite : Boolean) return Boolean;

   function Write_Secret_Bytes_Under
     (Root      : String;
      Path      : String;
      Overwrite : Boolean) return Boolean
   is
      package SIO renames Ada.Streams.Stream_IO;
      Tmp : constant String := Dasyure_FS_Helpers.Temp_Path (Path, Writer_Token);
      File : SIO.File_Type;
      Locked : Boolean := False;
      Target_Existed : Boolean := False;
      Renamed : Boolean := False;
      Rename_Error : Integer := 0;
   begin
      if not Check_Pair ("write-secret", Root, Tmp, Path) then
         return False;
      end if;

      if not Try_Acquire (Path, Operation => "write-secret") then
         return False;
      end if;
      Locked := True;

      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      SIO.Create (File, SIO.Out_File, Tmp);

      declare
         Tmp_Name : C_Strings.chars_ptr := C_Strings.New_String (Tmp);
         Chmod_Result : constant C.int :=
           C_Chmod (Tmp_Name, C.int (Owner_Read_Write_Only));
      begin
         C_Strings.Free (Tmp_Name);

         if Chmod_Result /= 0 then
            SIO.Close (File);
            Ada.Directories.Delete_File (Tmp);
            Release (Path);
            Locked := False;
            Log_Retry ("write-secret-chmod-failed", Path, 1, "chmod");
            return False;
         end if;
      end;

      -- Publish byte-exact private uploads without a body-sized stack array.
      declare
         Buffer : Ada.Streams.Stream_Element_Array (1 .. 4096);
         Cursor : Natural := 0;
      begin
         while Cursor < Length loop
            declare
               Count : constant Positive := Positive'Min (Buffer'Length, Length - Cursor);
            begin
               for Offset in 0 .. Count - 1 loop
                  Buffer (Ada.Streams.Stream_Element_Offset (Offset + 1)) :=
                    Character'Pos (Byte (Cursor + Offset + 1));
               end loop;
               SIO.Write (File, Buffer (1 .. Ada.Streams.Stream_Element_Offset (Count)));
               Cursor := Cursor + Count;
            end;
         end loop;
      end;
      SIO.Close (File);

      Target_Existed := Ada.Directories.Exists (Path);
      if not Overwrite and then Target_Existed then
         Ada.Directories.Delete_File (Tmp);
         Release (Path);
         Locked := False;
         return False;
      end if;
      if Overwrite and then Target_Existed then
         declare
            Before : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
              Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                (Dasyure_FS_Helpers.Before_Rename,
                 Rename_Succeeded => False);
         begin
            pragma Assert
              (Before = Dasyure_FS_Helpers.Old_Target_Retained);
         end;
      end if;
      Renamed :=
        (if Overwrite
         then Atomic_Replace_Native (Tmp, Path)
         else Rename_No_Replace_Native (Tmp, Path, Rename_Error));
      if Overwrite and then Target_Existed then
         declare
            After : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
              Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                (Dasyure_FS_Helpers.After_Rename, Renamed);
         begin
            pragma Assert
              (After = Dasyure_FS_Helpers.Old_Target_Retained
               or else
               After = Dasyure_FS_Helpers.New_Target_Published);
         end;
      end if;
      if not Renamed then
         if Ada.Directories.Exists (Tmp) then
            Ada.Directories.Delete_File (Tmp);
         end if;
         Release (Path);
         Locked := False;
         Log_Retry
           ("write-secret-rename-failed", Path, 1,
            Integer'Image (Rename_Error));
         return False;
      end if;
      Release (Path);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;

         Remove_Unfinished (Tmp);
         if Locked then
            Release (Path);
         end if;

         Log_Retry
           ("write-secret-failed", Path, 1, Ada.Exceptions.Exception_Name (Error));
         return False;
   end Write_Secret_Bytes_Under;

   function Write_Secret_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := True) return Boolean
   is
      function Byte (Index : Positive) return Character is
        (Value (Value'First + Index - 1));
      function Write is new Write_Secret_Bytes_Under (Value'Length, Byte);
   begin
      return Write (Root, Path, Overwrite);
   end Write_Secret_File_Under;

   function Write_Secret_File_Under
     (Root      : String;
      Path      : String;
      Value     : Ada.Strings.Unbounded.Unbounded_String;
      Overwrite : Boolean := True) return Boolean
   is
      function Byte (Index : Positive) return Character is
        (Ada.Strings.Unbounded.Element (Value, Index));
      function Write is new Write_Secret_Bytes_Under
        (Ada.Strings.Unbounded.Length (Value), Byte);
   begin
      return Write (Root, Path, Overwrite);
   end Write_Secret_File_Under;

   function Write_Exact_Text_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := True) return Boolean
   is
      Mode : constant Dasyure_FS_Helpers.Text_Write_Mode :=
        Dasyure_FS_Helpers.Preserve_Exact;
   begin
      if not Dasyure_FS_Helpers.Text_Write_Preserves_Exact (Mode) then
         return False;
      end if;

      return Write_Raw_File_Under
        (Root      => Root,
         Path      => Path,
         Value     => Value,
         Overwrite => Overwrite);
   end Write_Exact_Text_File_Under;

   function Write_Durable_Exact_Text_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := False) return Boolean
   is
      package SIO renames Ada.Streams.Stream_IO;
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
      Tmp : constant String := Dasyure_FS_Helpers.Temp_Path (Path, Writer_Token);
      File : SIO.File_Type;
      Target_Existed : Boolean := False;
      Renamed : Boolean := False;
      Rename_Error : Integer := 0;
   begin
      if not Check_Pair ("write-durable", Root, Parent, Path)
        or else not Spool_Path_Allowed (Root, Path)
        or else not Spool_Path_Allowed (Root, Tmp)
      then
         return False;
      end if;

      Ada.Directories.Create_Path (Parent);
      SIO.Create (File, SIO.Out_File, Tmp);
      if Value'Length > 0 then
         declare
            Buffer : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Value'Length));
         begin
            for Index in Value'Range loop
               Buffer
                 (Ada.Streams.Stream_Element_Offset
                    (Index - Value'First + 1)) :=
                   Ada.Streams.Stream_Element
                     (Character'Pos (Value (Index)));
            end loop;
            SIO.Write (File, Buffer);
         end;
      end if;
      SIO.Close (File);

      Target_Existed := Ada.Directories.Exists (Path);
      if not Overwrite and then Target_Existed then
         Ada.Directories.Delete_File (Tmp);
         return False;
      end if;

      if Overwrite then
         if Target_Existed then
            declare
               Before : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
                 Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                   (Dasyure_FS_Helpers.Before_Rename,
                    Rename_Succeeded => False);
            begin
               pragma Assert
                 (Before = Dasyure_FS_Helpers.Old_Target_Retained);
            end;
         end if;
         Renamed := Atomic_Replace_Native (Tmp, Path);
         if Target_Existed then
            declare
               After : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
                 Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                   (Dasyure_FS_Helpers.After_Rename, Renamed);
            begin
               pragma Assert
                 (After = Dasyure_FS_Helpers.Old_Target_Retained
                  or else
                  After = Dasyure_FS_Helpers.New_Target_Published);
            end;
         end if;
         if not Renamed then
            if Ada.Directories.Exists (Tmp) then
               Ada.Directories.Delete_File (Tmp);
            end if;
            Log_Retry ("write-durable-rename-failed", Path, 1, "rename");
            return False;
         end if;
      elsif not Rename_No_Replace_Native (Tmp, Path, Rename_Error) then
         if Ada.Directories.Exists (Tmp) then
            Ada.Directories.Delete_File (Tmp);
         end if;
         Log_Retry
           ("write-durable-no-replace-failed", Path, 1,
            Integer'Image (Rename_Error));
         return False;
      end if;

      if not Sync_Native_Path (Path)
        or else not Sync_Native_Path (Parent)
      then
         Log_Retry ("write-durable-sync-failed", Path, 1, "fsync");
         return False;
      end if;

      return True;
   exception
      when Error : others =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Remove_Unfinished (Tmp);
         Log_Retry
           ("write-durable-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Write_Durable_Exact_Text_File_Under;

   function Write_Durable_Exact_Storage_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := True) return Boolean
   is
      package SIO renames Ada.Streams.Stream_IO;
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
      Tmp    : constant String := Dasyure_FS_Helpers.Temp_Path (Path, Writer_Token);
      File   : SIO.File_Type;
      Locked : Boolean := False;
      Target_Existed : Boolean := False;
      Renamed : Boolean := False;
      Rename_Error : Integer := 0;
   begin
      if not Check_Pair ("write-storage-durable", Root, Parent, Path)
        or else not Path_Allowed (Root, Tmp)
      then
         return False;
      end if;

      if not Try_Acquire (Path, Operation => "write-storage-durable") then
         return False;
      end if;
      Locked := True;

      Ada.Directories.Create_Path (Parent);
      SIO.Create (File, SIO.Out_File, Tmp);
      if Value'Length > 0 then
         declare
            Buffer : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Value'Length));
         begin
            for Index in Value'Range loop
               Buffer
                 (Ada.Streams.Stream_Element_Offset
                    (Index - Value'First + 1)) :=
                   Ada.Streams.Stream_Element
                     (Character'Pos (Value (Index)));
            end loop;
            SIO.Write (File, Buffer);
         end;
      end if;
      SIO.Close (File);

      Target_Existed := Ada.Directories.Exists (Path);
      if not Overwrite and then Target_Existed then
         Ada.Directories.Delete_File (Tmp);
         Release (Path);
         Locked := False;
         return False;
      end if;

      if Overwrite then
         if Target_Existed then
            declare
               Before : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
                 Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                   (Dasyure_FS_Helpers.Before_Rename,
                    Rename_Succeeded => False);
            begin
               pragma Assert
                 (Before = Dasyure_FS_Helpers.Old_Target_Retained);
            end;
         end if;
         Renamed := Atomic_Replace_Native (Tmp, Path);
         if Target_Existed then
            declare
               After : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
                 Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                   (Dasyure_FS_Helpers.After_Rename, Renamed);
            begin
               pragma Assert
                 (After = Dasyure_FS_Helpers.Old_Target_Retained
                  or else
                  After = Dasyure_FS_Helpers.New_Target_Published);
            end;
         end if;
         if not Renamed then
            if Ada.Directories.Exists (Tmp) then
               Ada.Directories.Delete_File (Tmp);
            end if;
            Release (Path);
            Locked := False;
            Log_Retry
              ("write-storage-durable-rename-failed", Path, 1, "rename");
            return False;
         end if;
      elsif not Rename_No_Replace_Native (Tmp, Path, Rename_Error) then
         if Ada.Directories.Exists (Tmp) then
            Ada.Directories.Delete_File (Tmp);
         end if;
         Release (Path);
         Locked := False;
         Log_Retry
           ("write-storage-durable-no-replace-failed", Path, 1,
            Integer'Image (Rename_Error));
         return False;
      end if;

      if not Sync_Native_Path (Path)
        or else not Sync_Native_Path (Parent)
      then
         Release (Path);
         Locked := False;
         Log_Retry ("write-storage-durable-sync-failed", Path, 1, "fsync");
         return False;
      end if;

      Release (Path);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Remove_Unfinished (Tmp);
         if Locked then
            Release (Path);
         end if;
         Log_Retry
           ("write-storage-durable-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Write_Durable_Exact_Storage_File_Under;

   procedure Write_Durable_New_Storage_File_Under
     (Root   : String;
      Path   : String;
      Value  : String;
      Status : out Mutation_Status)
   is
      package SIO renames Ada.Streams.Stream_IO;
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
      Tmp    : constant String := Dasyure_FS_Helpers.Temp_Path (Path, Writer_Token);
      File   : SIO.File_Type;
      Locked : Boolean := False;
      Published : Boolean := False;
      Rename_Error : Integer := 0;

      procedure Remove_Temporary is
      begin
         if Ada.Directories.Exists (Tmp) then
            Ada.Directories.Delete_File (Tmp);
         end if;
      exception
         when others =>
            null;
      end Remove_Temporary;
   begin
      Status := IO_Failure;
      if not Check_Pair ("write-storage-new", Root, Parent, Path)
        or else not Path_Allowed (Root, Tmp)
      then
         Status := Invalid_Path;
         return;
      end if;

      if not Try_Acquire (Path, Operation => "write-storage-new") then
         return;
      end if;
      Locked := True;

      Ada.Directories.Create_Path (Parent);
      SIO.Create (File, SIO.Out_File, Tmp);
      if Value'Length > 0 then
         declare
            Buffer : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Value'Length));
         begin
            for Index in Value'Range loop
               Buffer
                 (Ada.Streams.Stream_Element_Offset
                    (Index - Value'First + 1)) :=
                   Ada.Streams.Stream_Element
                     (Character'Pos (Value (Index)));
            end loop;
            SIO.Write (File, Buffer);
         end;
      end if;
      SIO.Close (File);

      if not Sync_Native_Path (Tmp) then
         Remove_Temporary;
         Release (Path);
         Locked := False;
         return;
      end if;

      if not Rename_No_Replace_Native (Tmp, Path, Rename_Error) then
         Status :=
           (if Rename_Error = Error_Already_Exists then Target_Exists
            elsif Rename_Error = Error_No_Entry then Source_Missing
            else Ambiguous_Result);
         Remove_Temporary;
         Release (Path);
         Locked := False;
         return;
      end if;
      Published := True;

      if not Sync_Native_Path (Path)
        or else not Sync_Native_Path (Parent)
      then
         Status := Ambiguous_Result;
         Release (Path);
         Locked := False;
         return;
      end if;

      Status := Mutation_Succeeded;
      Release (Path);
      Locked := False;
   exception
      when Error : others =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         if Locked then
            if not Published then
               Remove_Temporary;
            end if;
            Release (Path);
         end if;
         Status := (if Published then Ambiguous_Result else IO_Failure);
         Log_Retry
           ("write-storage-new-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
   end Write_Durable_New_Storage_File_Under;

   function Write_Raw_File_Range_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      First     : Natural;
      Last      : Natural;
      Overwrite : Boolean := True) return Boolean
   is
      Tmp : constant String := Dasyure_FS_Helpers.Temp_Path (Path, Writer_Token);
      File : GNAT.OS_Lib.File_Descriptor := GNAT.OS_Lib.Invalid_FD;
      Locked : Boolean := False;
      Has_Data : constant Boolean := Value'Length > 0;
      Target_Existed : Boolean := False;
      Renamed : Boolean := False;
      Rename_Error : Integer := 0;
   begin
      if not Check_Pair ("write-raw", Root, Tmp, Path) then
         return False;
      end if;

      if (not Has_Data and then (First /= 0 or else Last /= 0))
        or else
          (Has_Data
           and then
             (First not in Value'Range
              or else Last not in Value'Range
              or else First > Last))
      then
         Log_Retry ("write-raw-invalid-range", Path, 1, "range");
         return False;
      end if;

      if not Try_Acquire (Path, Operation => "write-raw") then
         return False;
      end if;
      Locked := True;

      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      File := GNAT.OS_Lib.Create_File (Tmp, GNAT.OS_Lib.Binary);
      if File = GNAT.OS_Lib.Invalid_FD then
         raise Ada.IO_Exceptions.Use_Error with "cannot create raw file";
      end if;

      if Has_Data then
         declare
            Index : Natural := First;
         begin
            while Index <= Last loop
               declare
                  Count : constant Natural :=
                    Natural'Min (65_536, Last - Index + 1);
                  Written : constant Integer :=
                    GNAT.OS_Lib.Write
                      (File, Value (Index)'Address, Integer (Count));
               begin
                  if Written /= Integer (Count) then
                     raise Ada.IO_Exceptions.Device_Error
                       with "short raw file write";
                  end if;

                  Index := Index + Count;
               end;
            end loop;
         end;
      end if;

      GNAT.OS_Lib.Close (File);
      File := GNAT.OS_Lib.Invalid_FD;

      Target_Existed := Ada.Directories.Exists (Path);
      if not Overwrite and then Target_Existed then
         Ada.Directories.Delete_File (Tmp);
         Release (Path);
         Locked := False;
         return False;
      end if;
      if Overwrite and then Target_Existed then
         declare
            Before : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
              Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                (Dasyure_FS_Helpers.Before_Rename,
                 Rename_Succeeded => False);
         begin
            pragma Assert
              (Before = Dasyure_FS_Helpers.Old_Target_Retained);
         end;
      end if;
      Renamed :=
        (if Overwrite
         then Atomic_Replace_Native (Tmp, Path)
         else Rename_No_Replace_Native (Tmp, Path, Rename_Error));
      if Overwrite and then Target_Existed then
         declare
            After : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
              Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                (Dasyure_FS_Helpers.After_Rename, Renamed);
         begin
            pragma Assert
              (After = Dasyure_FS_Helpers.Old_Target_Retained
               or else
               After = Dasyure_FS_Helpers.New_Target_Published);
         end;
      end if;
      if not Renamed then
         if Ada.Directories.Exists (Tmp) then
            Ada.Directories.Delete_File (Tmp);
         end if;
         Release (Path);
         Locked := False;
         Log_Retry
           ("write-raw-rename-failed", Path, 1,
            Integer'Image (Rename_Error));
         return False;
      end if;
      Release (Path);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if File /= GNAT.OS_Lib.Invalid_FD then
            GNAT.OS_Lib.Close (File);
         end if;

         Remove_Unfinished (Tmp);
         if Locked then
            Release (Path);
         end if;

         Log_Retry
           ("write-raw-failed", Path, 1, Ada.Exceptions.Exception_Name (Error));
         return False;
   end Write_Raw_File_Range_Under;

   function Write_Raw_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := True) return Boolean
   is
   begin
      return Write_Raw_File_Range_Under
        (Root      => Root,
         Path      => Path,
         Value     => Value,
         First     => (if Value'Length = 0 then 0 else Value'First),
         Last      => (if Value'Length = 0 then 0 else Value'Last),
         Overwrite => Overwrite);
   end Write_Raw_File_Under;

   function Copy_File_Under
     (Source_Root : String;
      Source_Path : String;
      Target_Root : String;
      Target_Path : String;
      Overwrite   : Boolean := True) return Boolean
   is
      Data : Unbounded_String;
   begin
      if not Check_Path ("copy-read", Source_Root, Source_Path)
        or else not Check_Path ("copy-write", Target_Root, Target_Path)
      then
         return False;
      end if;

      Data := To_Unbounded_String
        (Read_Text_File_Under (Source_Root, Source_Path));
      return Write_Raw_File_Under
        (Target_Root, Target_Path, To_String (Data), Overwrite);
   exception
      when Error : others =>
         Log_Retry
           ("copy-file-failed", Target_Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Copy_File_Under;

   function Append_Storage_Line_Under
     (Root  : String;
      Path  : String;
      Value : String) return Boolean
   is
      package SIO renames Ada.Streams.Stream_IO;
      File   : SIO.File_Type;
      Locked : Boolean := False;
      Line   : constant String := Value & ASCII.LF;
   begin
      if not Check_Path ("append-storage-line", Root, Path) then
         return False;
      elsif not Try_Acquire (Path, Operation => "append-storage-line") then
         return False;
      end if;
      Locked := True;
      SIO.Open (File, SIO.Append_File, Path);
      if Line'Length > 0 then
         declare
            Buffer : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Line'Length));
         begin
            for Index in Line'Range loop
               Buffer
                 (Ada.Streams.Stream_Element_Offset
                    (Index - Line'First + 1)) :=
                   Ada.Streams.Stream_Element (Character'Pos (Line (Index)));
            end loop;
            SIO.Write (File, Buffer);
         end;
      end if;
      SIO.Close (File);
      Release (Path);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         if Locked then
            Release (Path);
         end if;
         Log_Retry
           ("append-storage-line-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Append_Storage_Line_Under;

   procedure For_Each_Line_Under
     (Root, Path : String;
      Process    : not null access procedure
        (Line : String; Continue : out Boolean);
      Complete   : out Boolean)
   is
      File : Ada.Text_IO.File_Type;
   begin
      Complete := False;
      if not Check_Path ("read-storage-lines", Root, Path) then
         return;
      end if;
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Path);
      while not Ada.Text_IO.End_Of_File (File) loop
         declare
            Continue : Boolean := True;
         begin
            Process (Ada.Text_IO.Get_Line (File), Continue);
            exit when not Continue;
         end;
      end loop;
      Ada.Text_IO.Close (File);
      Complete := True;
   exception
      when others =>
         if Ada.Text_IO.Is_Open (File) then
            Ada.Text_IO.Close (File);
         end if;
         Complete := False;
   end For_Each_Line_Under;

   function Append_Line_Under
     (Root  : String;
      Path  : String;
      Value : String) return Boolean
   is
      Tmp      : constant String := Dasyure_FS_Helpers.Temp_Path (Path, Writer_Token);
      In_File  : Ada.Text_IO.File_Type;
      Out_File : Ada.Text_IO.File_Type;
      Locked   : Boolean := False;
      Target_Existed : Boolean := False;
      Renamed  : Boolean := False;
      Rename_Error : Integer := 0;
   begin
      if not Check_Pair ("append-line", Root, Tmp, Path) then
         return False;
      end if;

      if not Try_Acquire (Path, Operation => "append-line") then
         return False;
      end if;
      Locked := True;

      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      Target_Existed := Ada.Directories.Exists (Path);
      Ada.Text_IO.Create (Out_File, Ada.Text_IO.Out_File, Tmp);
      if Target_Existed then
         Ada.Text_IO.Open (In_File, Ada.Text_IO.In_File, Path);
         while not Ada.Text_IO.End_Of_File (In_File) loop
            Ada.Text_IO.Put_Line (Out_File, Ada.Text_IO.Get_Line (In_File));
         end loop;
         Ada.Text_IO.Close (In_File);
      end if;
      Ada.Text_IO.Put_Line (Out_File, Value);
      Ada.Text_IO.Close (Out_File);

      if Target_Existed then
         declare
            Before : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
              Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                (Dasyure_FS_Helpers.Before_Rename,
                 Rename_Succeeded => False);
         begin
            pragma Assert
              (Before = Dasyure_FS_Helpers.Old_Target_Retained);
         end;
         Renamed := Atomic_Replace_Native (Tmp, Path);
         declare
            After : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
              Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                (Dasyure_FS_Helpers.After_Rename, Renamed);
         begin
            pragma Assert
              (After = Dasyure_FS_Helpers.Old_Target_Retained
               or else
               After = Dasyure_FS_Helpers.New_Target_Published);
         end;
      else
         Renamed := Rename_No_Replace_Native (Tmp, Path, Rename_Error);
      end if;
      if not Renamed then
         if Ada.Directories.Exists (Tmp) then
            Ada.Directories.Delete_File (Tmp);
         end if;
         Release (Path);
         Locked := False;
         Log_Retry
           ("append-line-rename-failed", Path, 1,
            Integer'Image (Rename_Error));
         return False;
      end if;

      Release (Path);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if Ada.Text_IO.Is_Open (In_File) then
            Ada.Text_IO.Close (In_File);
         end if;
         if Ada.Text_IO.Is_Open (Out_File) then
            Ada.Text_IO.Close (Out_File);
         end if;

         Remove_Unfinished (Tmp);
         if Locked then
            Release (Path);
         end if;

         Log_Retry
           ("append-line-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Append_Line_Under;

   function Sync_Existing_File_Under
     (Root, Path : String; Spool : Boolean) return Boolean
   is
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
      Locked : Boolean := False;
      Synced : Boolean := False;
      Operation : constant String :=
        (if Spool then "sync-spool-file" else "sync-storage-file");

      --  The storage gate guards storage files; the spool has none.
      procedure Unlock is
      begin
         if not Spool then
            Release (Path);
         end if;
         Locked := False;
      end Unlock;
   begin
      if not Check_Pair (Operation, Root, Parent, Path)
        or else (Spool and then not Spool_V2_Path_Allowed (Root, Path))
        or else not (Spool or else Try_Acquire (Path, Operation => Operation))
      then
         return False;
      end if;
      Locked := True;
      Synced :=
        Probe_Path_Under (Root, Path) = Probe_Present
        and then Ada.Directories.Kind (Path) = Ada.Directories.Ordinary_File
        and then not Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.Before_File_Sync)
        and then Sync_Native_Path (Path)
        and then not Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_File_Sync)
        and then not Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.Before_Directory_Sync)
        and then Sync_Native_Path (Parent)
        and then not Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_Directory_Sync);
      Unlock;
      if not Synced then
         Log_Retry (Operation & "-failed", Path, 1, "durability-unconfirmed");
      end if;
      return Synced;
   exception
      when Error : others =>
         if Locked then
            Unlock;
         end if;
         Log_Retry
           (Operation & "-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Sync_Existing_File_Under;

   function Sync_Storage_File_Under (Root, Path : String) return Boolean is
     (Sync_Existing_File_Under (Root, Path, Spool => False));

   function Sync_Spool_File_Under (Root, Path : String) return Boolean is
     (Sync_Existing_File_Under (Root, Path, Spool => True));

   function Delete_Line_Under
     (Root  : String;
      Path  : String;
      Value : String) return Boolean
   is
      Tmp      : constant String := Dasyure_FS_Helpers.Temp_Path (Path, Writer_Token);
      In_File  : Ada.Text_IO.File_Type;
      Out_File : Ada.Text_IO.File_Type;
      Locked   : Boolean := False;
      Renamed  : Boolean := False;
   begin
      if not Check_Pair ("delete-line", Root, Tmp, Path) then
         return False;
      end if;

      if not Try_Acquire (Path, Operation => "delete-line") then
         return False;
      end if;
      Locked := True;

      case Probe_Path_Under (Root, Path) is
         when Probe_Missing =>
            Release (Path);
            Locked := False;
            return True;
         when Probe_Indeterminate =>
            Release (Path);
            Locked := False;
            Log_Retry
              ("delete-line-probe-indeterminate", Path, 1,
               "metadata-not-definitive");
            return False;
         when Probe_Present =>
            null;
      end case;

      Ada.Text_IO.Open (In_File, Ada.Text_IO.In_File, Path);
      Ada.Text_IO.Create (Out_File, Ada.Text_IO.Out_File, Tmp);
      while not Ada.Text_IO.End_Of_File (In_File) loop
         declare
            Line : constant String := Ada.Text_IO.Get_Line (In_File);
         begin
            if Line /= "" and then Line /= Value then
               Ada.Text_IO.Put_Line (Out_File, Line);
            end if;
         end;
      end loop;
      Ada.Text_IO.Close (In_File);
      Ada.Text_IO.Close (Out_File);

      --  Path existed when this mutation began.  Replace it with one native
      --  atomic rename even when the resulting index is empty: readers may
      --  observe the old file or the complete new file, never a missing
      --  canonical path between delete and rename.
      declare
         Before : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
           Dasyure_FS_Helpers.Atomic_Overwrite_Observation
             (Dasyure_FS_Helpers.Before_Rename,
              Rename_Succeeded => False);
      begin
         pragma Assert
           (Before = Dasyure_FS_Helpers.Old_Target_Retained);
      end;

      Renamed := Atomic_Replace_Native (Tmp, Path);
      declare
         After : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
           Dasyure_FS_Helpers.Atomic_Overwrite_Observation
             (Dasyure_FS_Helpers.After_Rename, Renamed);
      begin
         pragma Assert
           (After = Dasyure_FS_Helpers.Old_Target_Retained
            or else
            After = Dasyure_FS_Helpers.New_Target_Published);
      end;

      if not Renamed then
         if Ada.Directories.Exists (Tmp) then
            Ada.Directories.Delete_File (Tmp);
         end if;
         Release (Path);
         Locked := False;
         Log_Retry ("delete-line-rename-failed", Path, 1, "rename");
         return False;
      end if;

      Release (Path);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if Ada.Text_IO.Is_Open (In_File) then
            Ada.Text_IO.Close (In_File);
         end if;
         if Ada.Text_IO.Is_Open (Out_File) then
            Ada.Text_IO.Close (Out_File);
         end if;
         Remove_Unfinished (Tmp);
         if Locked then
            Release (Path);
         end if;

         Log_Retry
           ("delete-line-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Delete_Line_Under;

   function Delete_File_Under (Root, Path : String) return Boolean is
      Locked : Boolean := False;
   begin
      if not Check_Path ("delete-file", Root, Path) then
         return False;
      end if;

      if not Try_Acquire (Path, Operation => "delete-file") then
         return False;
      end if;
      Locked := True;

      case Probe_Path_Under (Root, Path) is
         when Probe_Missing =>
            null;
         when Probe_Indeterminate =>
            Release (Path);
            Locked := False;
            Log_Retry
              ("delete-file-probe-indeterminate", Path, 1,
               "metadata-not-definitive");
            return False;
         when Probe_Present =>
            Ada.Directories.Delete_File (Path);
      end case;

      Release (Path);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if Locked then
            Release (Path);
         end if;

         Log_Retry
           ("delete-file-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Delete_File_Under;

   function Delete_Keystore_File_Under
     (Root, Path : String) return Boolean
   is
      Locked : Boolean := False;
   begin
      if not Check_Path ("keystore-delete-file", Root, Path) then
         return False;
      end if;

      if not Try_Acquire_Keystore (Operation => "keystore-delete-file") then
         return False;
      end if;
      Locked := True;

      case Probe_Path_Under (Root, Path) is
         when Probe_Missing =>
            null;
         when Probe_Indeterminate =>
            Release_Keystore;
            Locked := False;
            Log_Retry
              ("keystore-delete-file-probe-indeterminate", Path, 1,
               "metadata-not-definitive");
            return False;
         when Probe_Present =>
            Ada.Directories.Delete_File (Path);
      end case;

      Release_Keystore;
      Locked := False;
      return True;
   exception
      when Error : others =>
         if Locked then
            Release_Keystore;
         end if;

         Log_Retry
           ("keystore-delete-file-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Delete_Keystore_File_Under;

   function Rename_Under (Root, Source, Target : String) return Boolean is
      Locked : Boolean := False;
   begin
      if not Check_Pair ("rename", Root, Source, Target) then
         return False;
      end if;

      if not Try_Acquire_Pair (Source, Target, "rename") then
         return False;
      end if;
      Locked := True;
      Dasyure_FS_Test_Hooks.Stall
        (Dasyure_FS_Test_Hooks.Stall_Rename, Target);
      Ada.Directories.Rename (Source, Target);
      Release_Pair (Source, Target);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if Locked then
            Release_Pair (Source, Target);
         end if;

         Log_Retry
           ("rename-failed", Source, 1, Ada.Exceptions.Exception_Name (Error));
         return False;
   end Rename_Under;

   function Durable_Delete_File_Under
     (Root, Path : String) return Boolean
   is
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      if not Check_Pair ("delete-durable", Root, Parent, Path)
        or else not Spool_Path_Allowed (Root, Path)
      then
         return False;
      end if;

      case Probe_Path_Under (Root, Path) is
         when Probe_Missing =>
            null;
         when Probe_Indeterminate =>
            Log_Retry
              ("delete-durable-probe-indeterminate", Path, 1,
               "metadata-not-definitive");
            return False;
         when Probe_Present =>
            Ada.Directories.Delete_File (Path);
      end case;

      if not Sync_Native_Path (Parent) then
         Log_Retry ("delete-durable-sync-failed", Path, 1, "fsync");
         return False;
      end if;

      return True;
   exception
      when Error : others =>
         Log_Retry
           ("delete-durable-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Durable_Delete_File_Under;

   function Durable_Delete_Storage_File_Under
     (Root, Path : String) return Boolean
   is
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
      Locked : Boolean := False;
   begin
      if not Check_Pair ("delete-storage-durable", Root, Parent, Path) then
         return False;
      end if;
      if not Try_Acquire (Path, Operation => "delete-storage-durable") then
         return False;
      end if;
      Locked := True;
      case Probe_Path_Under (Root, Path) is
         when Probe_Missing =>
            null;
         when Probe_Indeterminate =>
            Release (Path);
            Locked := False;
            Log_Retry
              ("delete-storage-durable-probe-indeterminate", Path, 1,
               "metadata-not-definitive");
            return False;
         when Probe_Present =>
            Ada.Directories.Delete_File (Path);
      end case;
      if not Sync_Native_Path (Parent) then
         Release (Path);
         Locked := False;
         Log_Retry ("delete-storage-durable-sync-failed", Path, 1, "fsync");
         return False;
      end if;
      Release (Path);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if Locked then
            Release (Path);
         end if;
         Log_Retry
           ("delete-storage-durable-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Durable_Delete_Storage_File_Under;

   function Durable_Rename_Storage_Under
     (Root, Source, Target : String) return Boolean
   is
      Source_Parent : constant String :=
        Ada.Directories.Containing_Directory (Source);
      Target_Parent : constant String :=
        Ada.Directories.Containing_Directory (Target);
   begin
      if not Check_Pair ("rename-storage-durable", Root, Source, Target)
        or else not Check_Path ("rename-storage-durable-source-parent", Root,
                                Source_Parent)
        or else not Check_Path ("rename-storage-durable-target-parent", Root,
                                Target_Parent)
      then
         return False;
      end if;
      --  Ada.Directories.Rename refuses an existing Target: a copy is
      --  never replaced in place, only placed beside and the old removed.
      Ada.Directories.Rename (Source, Target);
      if not Sync_Native_Path (Target)
        or else not Sync_Native_Path (Source_Parent)
        or else
          (Source_Parent /= Target_Parent
           and then not Sync_Native_Path (Target_Parent))
      then
         Log_Retry ("rename-storage-durable-sync-failed", Target, 1, "fsync");
         return False;
      end if;
      return True;
   exception
      when Error : others =>
         Log_Retry
           ("rename-storage-durable-failed", Source, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Durable_Rename_Storage_Under;


   function Durable_Replace_Storage_File_Under
     (Root, Source, Target : String) return Boolean
   is
      Source_Parent : constant String :=
        Ada.Directories.Containing_Directory (Source);
      Target_Parent : constant String :=
        Ada.Directories.Containing_Directory (Target);
      Locked : Boolean := False;
   begin
      if not Check_Pair ("replace-storage-durable", Root, Source, Target)
        or else not Check_Path
          ("replace-storage-durable-source-parent", Root, Source_Parent)
        or else not Check_Path
          ("replace-storage-durable-target-parent", Root, Target_Parent)
      then
         return False;
      end if;
      if not Try_Acquire_Pair (Source, Target, "replace-storage-durable")
      then
         return False;
      end if;
      Locked := True;
      if not Atomic_Replace_Native (Source, Target) then
         Release_Pair (Source, Target);
         Locked := False;
         Log_Retry ("replace-storage-durable-failed", Target, 1, "rename");
         return False;
      end if;
      declare
         Synced : constant Boolean :=
           Sync_Native_Path (Target)
           and then Sync_Native_Path (Source_Parent)
           and then Sync_Native_Path (Target_Parent);
      begin
         Release_Pair (Source, Target);
         Locked := False;
         if not Synced then
            Log_Retry
              ("replace-storage-durable-sync-failed", Target, 1, "fsync");
            return False;
         end if;
         return True;
      end;
   exception
      when Error : others =>
         if Locked then
            Release_Pair (Source, Target);
         end if;
         Log_Retry
           ("replace-storage-durable-raise", Target, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Durable_Replace_Storage_File_Under;

   function Durable_Rename_Under
     (Root, Source, Target : String) return Boolean
   is
      Source_Parent : constant String :=
        Ada.Directories.Containing_Directory (Source);
      Target_Parent : constant String :=
        Ada.Directories.Containing_Directory (Target);
   begin
      if not Check_Pair ("rename-durable", Root, Source, Target)
        or else not Spool_Path_Allowed (Root, Source)
        or else not Spool_Path_Allowed (Root, Target)
        or else not Check_Path ("rename-durable-source-parent", Root,
                                Source_Parent)
        or else not Check_Path ("rename-durable-target-parent", Root,
                                Target_Parent)
      then
         return False;
      end if;

      Ada.Directories.Rename (Source, Target);

      if not Sync_Native_Path (Target)
        or else not Sync_Native_Path (Source_Parent)
        or else
          (Source_Parent /= Target_Parent
           and then not Sync_Native_Path (Target_Parent))
      then
         Log_Retry ("rename-durable-sync-failed", Target, 1, "fsync");
         return False;
      end if;

      return True;
   exception
      when Error : others =>
         Log_Retry
           ("rename-durable-failed", Source, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Durable_Rename_Under;

   function Durable_Create_Path_Under
     (Root, Path : String) return Boolean
   is
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
   begin
      if not Check_Pair ("create-path-durable", Root, Parent, Path)
        or else not Spool_Path_Allowed (Root, Path)
      then
         return False;
      end if;

      Ada.Directories.Create_Path (Path);
      if not Sync_Native_Path (Path)
        or else not Sync_Native_Path (Parent)
      then
         Log_Retry ("create-path-durable-sync-failed", Path, 1, "fsync");
         return False;
      end if;

      return True;
   exception
      when Error : others =>
         Log_Retry
           ("create-path-durable-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Durable_Create_Path_Under;

   function Durable_Create_Storage_Path_Under
     (Root, Path : String) return Boolean
   is
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
      Locked : Boolean := False;
   begin
      if not Check_Pair ("create-storage-path-durable", Root, Parent, Path)
        or else not Path_Allowed (Root, Path)
      then
         return False;
      end if;

      if not Try_Acquire (Path, Operation => "create-storage-path-durable") then
         return False;
      end if;
      Locked := True;

      Ada.Directories.Create_Path (Path);
      if not Sync_Native_Path (Path)
        or else not Sync_Native_Path (Parent)
      then
         Release (Path);
         Locked := False;
         Log_Retry
           ("create-storage-path-durable-sync-failed", Path, 1, "fsync");
         return False;
      end if;

      Release (Path);
      Locked := False;
      return True;
   exception
      when Error : others =>
         if Locked then
            Release (Path);
         end if;
         Log_Retry
           ("create-storage-path-durable-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
         return False;
   end Durable_Create_Storage_Path_Under;

   function Valid_Spool_Generation (Value : String) return Boolean is
   begin
      if Value'Length /= 20 then
         return False;
      end if;

      declare
         Normalized : constant String (1 .. 20) := Value;
      begin
         return Normalized (17) = '-'
           and then
             (for all Index in 1 .. 16 =>
                Normalized (Index) in '0' .. '9')
           and then
             (for all Index in 18 .. 20 =>
                Normalized (Index) in '0' .. '9' | 'A' .. 'F');
      end;
   end Valid_Spool_Generation;

   function Create_New_Mode_0600
     (Path : String) return GNAT.OS_Lib.File_Descriptor
   is
      Native_Path : C_Strings.chars_ptr := C_Strings.New_String (Path);
      Result : C.int;
   begin
      Result := C_Open_Create
        (Native_Path,
         Write_Only_Flag + Create_Flag + Exclusive_Flag
           + Close_On_Exec_Flag,
         C.int (Owner_Read_Write_Only));
      C_Strings.Free (Native_Path);
      return GNAT.OS_Lib.File_Descriptor (Result);
   exception
      when others =>
         if Native_Path /= C_Strings.Null_Ptr then
            C_Strings.Free (Native_Path);
         end if;
         return GNAT.OS_Lib.Invalid_FD;
   end Create_New_Mode_0600;

   function Write_All
     (File  : GNAT.OS_Lib.File_Descriptor;
      Value : String) return Boolean
   is
      Index : Natural := (if Value'Length = 0 then 0 else Value'First);
   begin
      while Value'Length > 0 and then Index <= Value'Last loop
         declare
            Count : constant Natural :=
              Natural'Min (65_536, Value'Last - Index + 1);
            Written : constant Integer :=
              GNAT.OS_Lib.Write
                (File, Value (Index)'Address, Integer (Count));
         begin
            if Written /= Integer (Count) then
               return False;
            end if;
            Index := Index + Count;
         end;
      end loop;
      return True;
   end Write_All;

   procedure Close_Native
     (File : in out GNAT.OS_Lib.File_Descriptor;
      OK   : out Boolean) is
   begin
      if File = GNAT.OS_Lib.Invalid_FD then
         OK := True;
      else
         OK := C_Close (C.int (File)) = 0;
         File := GNAT.OS_Lib.Invalid_FD;
      end if;
   end Close_Native;

   function Rename_No_Replace_Native
     (Source : String;
      Target : String;
      Error  : out Integer;
      Quiet_If_Missing : Boolean := False) return Boolean
   is
      Native_Source : C_Strings.chars_ptr := C_Strings.New_String (Source);
      --  Made in the body, so the handler frees the first if this fails.
      Native_Target : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Result : C.int;
   begin
      Native_Target := C_Strings.New_String (Target);
      Result := C_Renameat2
        (At_Current_Working_Directory,
         Native_Source,
         At_Current_Working_Directory,
         Native_Target,
         Rename_No_Replace_Flag);
      Error := (if Result = 0 then 0 else GNAT.OS_Lib.Errno);
      if Result /= 0 and then Error in
        Error_Invalid_Argument | Error_Not_Implemented | Error_Not_Supported
      then
         --  Linux NFS may not implement RENAME_NOREPLACE. All callers hold
         --  the canonical mutation gate and the basedir has one writer.
         --  Under that contract, an absence check followed by atomic rename
         --  preserves no-replace semantics without link/unlink crash windows.
         --  This is NOT a multi-process no-replace primitive.
         if GNAT.OS_Lib.Is_Symbolic_Link (Target) then
            Result := -1;
            Error := Error_Already_Exists;
         else
            Result := C_Access (Native_Target, File_Exists_Mode);
            if Result = 0 then
               Result := -1;
               Error := Error_Already_Exists;
            else
               Error := GNAT.OS_Lib.Errno;
               if Error = Error_No_Entry then
                  Result := C_Rename (Native_Source, Native_Target);
                  Error := (if Result = 0 then 0 else GNAT.OS_Lib.Errno);
               end if;
            end if;
         end if;
      end if;
      if Result /= 0 and then Quiet_If_Missing and then Error = Error_No_Entry
      then
         --  A spool transition whose file another task moved first: the
         --  loser of the race the DFA expects, which its caller reads as
         --  Source_Missing.  Not a fault.
         Dasyure_Log.Debug_XULF
           (Context => "fs.rename",
            Event => "no-replace-source-gone",
            Reason => "moved-by-another-task",
            File => "src/helpers/dasyure_fs.adb",
            Line => 1,
            Site => "xulf-7c2d9e41-5a8b-4f36-b0e7-3d1a6c9f2e58",
            Extra => Dasyure_Log.Field ("action", "rename-no-replace")
              & Dasyure_Log.Field ("source", Source)
              & Dasyure_Log.Field ("target", Target)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "action,source,target,retry");
      elsif Result /= 0 and then Error = Error_Already_Exists then
         --  A no-replace create finding its target is an answer, not a
         --  fault: callers compare the existing content and decide, and
         --  say so themselves when it is one.
         Dasyure_Log.Debug_XULF
           (Context => "fs.rename",
            Event => "no-replace-target-exists",
            Reason => "target-already-exists",
            File => "src/helpers/dasyure_fs.adb",
            Line => 1,
            Site => "xulf-f252ee65-4292-412f-87e3-794b301a97ed",
            Extra => Dasyure_Log.Field ("action", "rename-no-replace")
              & Dasyure_Log.Field ("source", Source)
              & Dasyure_Log.Field ("target", Target)
              & Dasyure_Log.Field ("errno", Error)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "action,source,target,errno,retry");
      elsif Result /= 0 then
         Dasyure_Log.Error_XULF
           (Context => "fs.rename",
            Event => "no-replace-failed",
            Reason => "native-rename-error",
            File => "src/helpers/dasyure_fs.adb",
            Line => 1,
            Site => "xulf-f252ee65-4292-412f-87e3-794b301a97ed",
            Extra => Dasyure_Log.Field ("action", "rename-no-replace")
              & Dasyure_Log.Field ("source", Source)
              & Dasyure_Log.Field ("target", Target)
              & Dasyure_Log.Field ("errno", Error)
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "action,source,target,errno,retry");
      end if;
      C_Strings.Free (Native_Source);
      C_Strings.Free (Native_Target);
      return Result = 0;
   exception
      when others =>
         Error := GNAT.OS_Lib.Errno;
         if Native_Source /= C_Strings.Null_Ptr then
            C_Strings.Free (Native_Source);
         end if;
         if Native_Target /= C_Strings.Null_Ptr then
            C_Strings.Free (Native_Target);
         end if;
         return False;
   end Rename_No_Replace_Native;

   procedure Durable_Create_Spool_Path_Under
     (Root   : String;
      Path   : String;
      Status : out Mutation_Status)
   is
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
      Native_Path : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Created : Boolean := False;
      Result  : C.int;
   begin
      Status := IO_Failure;
      if not Check_Pair ("create-spool-v2-path", Root, Parent, Path)
        or else not Spool_V2_Path_Allowed (Root, Path)
      then
         Status := Invalid_Path;
         return;
      end if;

      case Probe_Path_Under (Root, Path) is
         when Probe_Missing =>
            if Dasyure_FS_Test_Hooks.Trip
              (Dasyure_FS_Test_Hooks.Before_Create)
            then
               return;
            end if;

            Native_Path := C_Strings.New_String (Path);
            Result := C_Mkdir (Native_Path, Owner_Directory_Only);
            C_Strings.Free (Native_Path);
            Native_Path := C_Strings.Null_Ptr;
            if Result /= 0 then
               --  Another thread made it between the probe and the mkdir:
               --  the directory is there, which is all that was asked.
               if GNAT.OS_Lib.Errno /= Error_Already_Exists
                 or else Ada.Directories.Kind (Path) /= Ada.Directories.Directory
               then
                  return;
               end if;
            else
               Created := True;
            end if;

            if Created and then Dasyure_FS_Test_Hooks.Trip
              (Dasyure_FS_Test_Hooks.After_Create)
            then
               Status := Ambiguous_Result;
               return;
            end if;
         when Probe_Indeterminate =>
            Log_Retry
              ("create-spool-v2-probe-indeterminate", Path, 1,
               "metadata-not-definitive");
            return;
         when Probe_Present =>
            if Ada.Directories.Kind (Path) /= Ada.Directories.Directory then
               --  A stray non-directory entry (for example a retired
               --  activation marker file) occupies a path the spool
               --  layout requires to be a directory. Startup recovery
               --  must rebuild the layout rather than refuse to start, so
               --  the blocking entry is removed and the directory is then
               --  created normally.
               Native_Path := C_Strings.New_String (Path);
               Result := C_Unlink (Native_Path);
               C_Strings.Free (Native_Path);
               Native_Path := C_Strings.Null_Ptr;
               if Result /= 0 then
                  return;
               end if;

               Native_Path := C_Strings.New_String (Path);
               Result := C_Mkdir (Native_Path, Owner_Directory_Only);
               C_Strings.Free (Native_Path);
               Native_Path := C_Strings.Null_Ptr;
               if Result /= 0 then
                  return;
               end if;
               Created := True;
               Dasyure_Log.Debug_XULF
                 (Context => "fs.spool",
                  Event   => "layout-repaired",
                  Reason  => "blocking-file-removed",
                  File    => "src/helpers/dasyure_fs.adb",
                  Line    => 1,
                  Site    => "xulf-9d1e2f3a-4b5c-4d6e-8f7a-1b2c3d4e5f6a",
                  Extra   =>
                    Dasyure_Log.Field ("action", "create-spool-path")
                    & Dasyure_Log.Field ("path", Path)
                    & Dasyure_Log.Field ("retry", "false"),
                  Required_Fields => "action,path,retry");
            end if;
      end case;

      Native_Path := C_Strings.New_String (Path);
      Result := C_Chmod (Native_Path, Owner_Directory_Only);
      C_Strings.Free (Native_Path);
      Native_Path := C_Strings.Null_Ptr;
      if Result /= 0 then
         Status := (if Created then Ambiguous_Result else IO_Failure);
         return;
      end if;

      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.Before_Directory_Sync)
        or else not Sync_Native_Path (Path)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_Directory_Sync)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.Before_Directory_Sync)
        or else not Sync_Native_Path (Parent)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_Directory_Sync)
      then
         Status := (if Created then Ambiguous_Result else IO_Failure);
         return;
      end if;

      Status := Mutation_Succeeded;
   exception
      when Error : others =>
         if Native_Path /= C_Strings.Null_Ptr then
            C_Strings.Free (Native_Path);
         end if;
         Status := (if Created then Ambiguous_Result else IO_Failure);
         Log_Retry
           ("create-spool-v2-path-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
   end Durable_Create_Spool_Path_Under;

   procedure Durable_Write_Spool_File
     (Root       : String;
      Path       : String;
      Generation : String;
      Value      : String;
      Replace    : Boolean;
      Status     : out Mutation_Status)
   is
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
      Tmp : constant String :=
        (if Replace then Path & "." & Generation & ".replace.tmp"
         else Path & ".new.tmp");
      File : GNAT.OS_Lib.File_Descriptor := GNAT.OS_Lib.Invalid_FD;
      Renamed : Boolean := False;
      --  The staging file is this call's only once its exclusive create
      --  succeeded; one that already existed belongs to another write.
      Created_Tmp : Boolean := False;

      --  A write that stops after its staging file was created removes
      --  it: left there, it would refuse the next exclusive create of the
      --  same name -- a logical marker's, which is always the same name --
      --  until the next startup cleared it.
      procedure Discard_Tmp is
         Native : C_Strings.chars_ptr := C_Strings.New_String (Tmp);
         Ignored : C.int;
      begin
         Ignored := C_Unlink (Native);
         C_Strings.Free (Native);
      end Discard_Tmp;
      Closed  : Boolean;
      Native_Source : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Native_Target : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Rename_Result : C.int;
      Rename_Error  : Integer := 0;
      Target_Existed : Boolean := False;
   begin
      Status := IO_Failure;
      if not Check_Pair ("write-spool-v2", Root, Parent, Path)
        or else not Spool_V2_Path_Allowed (Root, Path)
        or else not Spool_V2_Path_Allowed (Root, Tmp)
        or else (Replace and then not Valid_Spool_Generation (Generation))
      then
         Status := Invalid_Path;
         return;
      end if;

      case Probe_Path_Under (Root, Path) is
         when Probe_Missing =>
            if Replace then
               Status := Source_Missing;
               return;
            end if;
         when Probe_Indeterminate =>
            Status := IO_Failure;
            Log_Retry
              ("write-spool-v2-probe-indeterminate", Path, 1,
               "metadata-not-definitive");
            return;
         when Probe_Present =>
            if not Replace then
               Status := Target_Exists;
               return;
            end if;
      end case;

      Target_Existed := Replace;

      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.Before_Create)
      then
         return;
      end if;

      File := Create_New_Mode_0600 (Tmp);
      if File = GNAT.OS_Lib.Invalid_FD then
         return;
      end if;
      Created_Tmp := True;
      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.After_Create)
      then
         Close_Native (File, Closed);
         Discard_Tmp;
         return;
      end if;

      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.Before_Write)
        or else not Write_All (File, Value)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_Write)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.Before_File_Sync)
        or else C_Fsync (C.int (File)) /= 0
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_File_Sync)
      then
         Close_Native (File, Closed);
         Discard_Tmp;
         return;
      end if;

      Close_Native (File, Closed);
      if not Closed then
         Discard_Tmp;
         return;
      end if;

      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.Before_Rename)
      then
         Discard_Tmp;
         return;
      end if;

      if Replace then
         declare
            Before : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
              Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                (Dasyure_FS_Helpers.Before_Rename,
                 Rename_Succeeded => False);
         begin
            pragma Assert
              (Target_Existed
               and then Before = Dasyure_FS_Helpers.Old_Target_Retained);
         end;
         Native_Source := C_Strings.New_String (Tmp);
         Native_Target := C_Strings.New_String (Path);
         Rename_Result := C_Rename (Native_Source, Native_Target);
         C_Strings.Free (Native_Source);
         C_Strings.Free (Native_Target);
         Native_Source := C_Strings.Null_Ptr;
         Native_Target := C_Strings.Null_Ptr;
         if Rename_Result /= 0 then
            declare
               After : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
                 Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                   (Dasyure_FS_Helpers.After_Rename,
                    Rename_Succeeded => False);
            begin
               pragma Assert
                 (After = Dasyure_FS_Helpers.Old_Target_Retained);
            end;
            Status := Ambiguous_Result;
            Discard_Tmp;
            return;
         end if;

         declare
            After : constant Dasyure_FS_Helpers.Atomic_Replace_Outcome :=
              Dasyure_FS_Helpers.Atomic_Overwrite_Observation
                (Dasyure_FS_Helpers.After_Rename,
                 Rename_Succeeded => True);
         begin
            pragma Assert
              (After = Dasyure_FS_Helpers.New_Target_Published);
         end;
      elsif not Rename_No_Replace_Native (Tmp, Path, Rename_Error) then
         Status :=
           (if Rename_Error = Error_Already_Exists then Target_Exists
            elsif Rename_Error = Error_No_Entry
              or else Rename_Error = Error_Not_Directory
            then Source_Missing
            else Ambiguous_Result);
         Discard_Tmp;
         return;
      end if;
      Renamed := True;

      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.After_Rename)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.Before_File_Sync)
        or else not Sync_Native_Path (Path)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_File_Sync)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.Before_Directory_Sync)
        or else not Sync_Native_Path (Parent)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_Directory_Sync)
      then
         Status := Ambiguous_Result;
         return;
      end if;

      Status := Mutation_Succeeded;
   exception
      when Error : others =>
         if Native_Source /= C_Strings.Null_Ptr then
            C_Strings.Free (Native_Source);
         end if;
         if Native_Target /= C_Strings.Null_Ptr then
            C_Strings.Free (Native_Target);
         end if;
         if File /= GNAT.OS_Lib.Invalid_FD then
            Close_Native (File, Closed);
         end if;
         if Created_Tmp then
            if not Renamed and then Ada.Directories.Exists (Tmp) then
               begin
                  Ada.Directories.Delete_File (Tmp);
               exception
                  when others => null;
               end;
            end if;
         end if;
         Status := (if Renamed then Ambiguous_Result else IO_Failure);
         Log_Retry
           ("write-spool-v2-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Error));
   end Durable_Write_Spool_File;

   procedure Write_Durable_New_Spool_File_Under
     (Root   : String;
      Path   : String;
      Value  : String;
      Status : out Mutation_Status) is
   begin
      Durable_Write_Spool_File
        (Root, Path, "", Value, Replace => False, Status => Status);
   end Write_Durable_New_Spool_File_Under;

   procedure Durable_Replace_Exact_Spool_File_Under
     (Root       : String;
      Path       : String;
      Generation : String;
      Value      : String;
      Status     : out Mutation_Status) is
   begin
      Durable_Write_Spool_File
        (Root, Path, Generation, Value, Replace => True, Status => Status);
   end Durable_Replace_Exact_Spool_File_Under;

   procedure Durable_Move_Spool_File_Under
     (Root       : String;
      Source     : String;
      Target     : String;
      Generation : String;
      Value      : String;
      Status     : out Mutation_Status) is
   begin
      Dasyure_Fault_Hang.Hang (Dasyure_Fault_Hang.Rename, Target);
      if Value'Length > 0 then
         Durable_Replace_Exact_Spool_File_Under
           (Root, Source, Generation, Value, Status);
         if Status /= Mutation_Succeeded then
            --  Old content or new, the file has not left its folder: the
            --  step did not happen and is redone.
            if Status = Ambiguous_Result then
               Status := IO_Failure;
            end if;
            return;
         end if;
      end if;
      Durable_Rename_No_Replace_Under (Root, Source, Target, Status);
      if Status /= Ambiguous_Result then
         return;
      end if;

      --  Never an uncertain answer.  The disk says where the file is, and
      --  Dasyure_Spool_Move_Helpers -- proved -- says what that means:
      --  in the source, the step did not happen; in the target, the
      --  rename is rolled back, so it did not happen either and is
      --  redone.  Only a target that cannot be renamed back is a step that
      --  happened: the file is there, and that folder's thread takes it.
      declare
         package Move renames Dasyure_Spool_Move_Helpers;
         use type Move.Next_Step;
         use type Move.Outcome;

         function Look (Path : String) return Move.Seen is
           (case Probe_Path_Under (Root, Path) is
              when Probe_Present => Move.Present,
              when Probe_Missing => Move.Missing,
              when others => Move.Unknown);

         Back : Mutation_Status;
      begin
         for Attempt in 1 .. 5 loop
            case Move.Next (Look (Source), Look (Target)) is
               when Move.Settled_Not_Moved =>
                  Status := IO_Failure;
               when Move.Roll_Back =>
                  Durable_Rename_No_Replace_Under (Root, Target, Source, Back);
                  if Back = Mutation_Succeeded then
                     Status := IO_Failure;
                  end if;
               when Move.Look_Again =>
                  null;
            end case;
            exit when Status /= Ambiguous_Result;
            delay 0.1;
         end loop;
         if Status = Ambiguous_Result then
            Status :=
              (if Move.Final (Look (Source), Look (Target)) = Move.Moved
               then Mutation_Succeeded else IO_Failure);
         end if;
      end;
      Dasyure_Log.Error_XULF
        (Context => "fs.spool-move",
         Event   => "rename-unconfirmed",
         Reason  =>
           (if Status = Mutation_Succeeded then "file-found-in-target"
            else "rolled-back-to-source"),
         File    => "src/helpers/dasyure_fs.adb",
         Line    => 1,
         Site    => "xulf-c4e1a8d2-6b3f-4a97-8e05-1d2f9b7c6a40",
         Extra   =>
           Dasyure_Log.Field ("source", Source)
           & Dasyure_Log.Field ("target", Target)
           & Dasyure_Log.Field ("retry", "true"),
         Required_Fields => "source,target,retry");
   end Durable_Move_Spool_File_Under;

   procedure Durable_Rename_No_Replace_Under
     (Root   : String;
      Source : String;
      Target : String;
      Status : out Mutation_Status)
   is
      Source_Parent : constant String :=
        Ada.Directories.Containing_Directory (Source);
      Target_Parent : constant String :=
        Ada.Directories.Containing_Directory (Target);
      Renamed : Boolean := False;
      Error   : Integer := 0;
   begin
      Status := IO_Failure;
      if not Check_Pair ("rename-spool-v2", Root, Source, Target)
        or else not Spool_V2_Path_Allowed (Root, Source)
        or else not Spool_V2_Path_Allowed (Root, Target)
        or else not Check_Path
          ("rename-spool-v2-source-parent", Root, Source_Parent)
        or else not Check_Path
          ("rename-spool-v2-target-parent", Root, Target_Parent)
      then
         Status := Invalid_Path;
         return;
      end if;

      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.Before_Rename)
      then
         return;
      end if;
      if not Rename_No_Replace_Native
        (Source, Target, Error, Quiet_If_Missing => True)
      then
         Status :=
           (if Error = Error_Already_Exists then Target_Exists
            elsif Error = Error_No_Entry or else Error = Error_Not_Directory
            then Source_Missing
            else Ambiguous_Result);
         return;
      end if;
      Renamed := True;

      --  Renamed into a folder whose own thread may take the file at once:
      --  gone from the target by the time it is synced is that thread
      --  having moved it on, which is this step done, not undone.  Its
      --  content was synced when it was written, and the folders' syncs
      --  below are what make the rename itself last.  Taken for a failed
      --  rename, it was rolled back and redone, the step logged as lost.
      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.After_Rename)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.Before_File_Sync)
        or else not (Sync_Native_Path (Target, Quiet_If_Missing => True)
                     or else Probe_Path_Under (Root, Target) = Probe_Missing)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_File_Sync)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.Before_Directory_Sync)
        or else not Sync_Native_Path (Source_Parent)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_Directory_Sync)
        or else
          (Source_Parent /= Target_Parent
           and then
             (Dasyure_FS_Test_Hooks.Trip
                (Dasyure_FS_Test_Hooks.Before_Directory_Sync)
              or else not Sync_Native_Path (Target_Parent)
              or else Dasyure_FS_Test_Hooks.Trip
                (Dasyure_FS_Test_Hooks.After_Directory_Sync)))
      then
         Status := Ambiguous_Result;
         return;
      end if;

      Status := Mutation_Succeeded;
   exception
      when Failure : others =>
         Status := (if Renamed then Ambiguous_Result else IO_Failure);
         Log_Retry
           ("rename-spool-v2-failed", Source, 1,
            Ada.Exceptions.Exception_Name (Failure));
   end Durable_Rename_No_Replace_Under;

   procedure Durable_Unlink_Spool_File_Under
     (Root   : String;
      Path   : String;
      Status : out Mutation_Status)
   is
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
      Native_Path : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Unlinked : Boolean := False;
      Result : C.int;
      Error  : Integer := 0;
   begin
      Status := IO_Failure;
      if not Check_Pair ("unlink-spool-v2", Root, Parent, Path)
        or else not Spool_V2_Path_Allowed (Root, Path)
      then
         Status := Invalid_Path;
         return;
      end if;
      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.Before_Unlink)
      then
         return;
      end if;

      Native_Path := C_Strings.New_String (Path);
      Result := C_Unlink (Native_Path);
      Error := (if Result = 0 then 0 else GNAT.OS_Lib.Errno);
      C_Strings.Free (Native_Path);
      Native_Path := C_Strings.Null_Ptr;
      if Result /= 0 then
         Status :=
           (if Error = Error_No_Entry or else Error = Error_Not_Directory
            then Source_Missing
            else Ambiguous_Result);
         return;
      end if;
      Unlinked := True;

      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.After_Unlink)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.Before_Directory_Sync)
        or else not Sync_Native_Path (Parent)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_Directory_Sync)
      then
         Status := Ambiguous_Result;
         return;
      end if;

      Status := Mutation_Succeeded;
   exception
      when Failure : others =>
         if Native_Path /= C_Strings.Null_Ptr then
            C_Strings.Free (Native_Path);
         end if;
         Status := (if Unlinked then Ambiguous_Result else IO_Failure);
         Log_Retry
           ("unlink-spool-v2-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Failure));
   end Durable_Unlink_Spool_File_Under;

   procedure Durable_Delete_Empty_Spool_Path_Under
     (Root   : String;
      Path   : String;
      Status : out Mutation_Status)
   is
      Parent : constant String := Ada.Directories.Containing_Directory (Path);
      Native_Path : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Removed : Boolean := False;
      Result  : C.int;
      Error   : Integer := 0;
   begin
      Status := IO_Failure;
      if not Check_Pair ("rmdir-spool-v2", Root, Parent, Path)
        or else not Spool_V2_Path_Allowed (Root, Path)
      then
         Status := Invalid_Path;
         return;
      end if;
      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.Before_Unlink)
      then
         return;
      end if;

      Native_Path := C_Strings.New_String (Path);
      Result := C_Rmdir (Native_Path);
      Error := (if Result = 0 then 0 else GNAT.OS_Lib.Errno);
      C_Strings.Free (Native_Path);
      Native_Path := C_Strings.Null_Ptr;
      if Result /= 0 then
         Status :=
           (if Error = Error_No_Entry or else Error = Error_Not_Directory
            then Source_Missing
            elsif Error = Error_Directory_Not_Empty then Directory_Not_Empty
            else IO_Failure);
         return;
      end if;
      Removed := True;

      if Dasyure_FS_Test_Hooks.Trip
        (Dasyure_FS_Test_Hooks.After_Unlink)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.Before_Directory_Sync)
        or else not Sync_Native_Path (Parent)
        or else Dasyure_FS_Test_Hooks.Trip
          (Dasyure_FS_Test_Hooks.After_Directory_Sync)
      then
         Status := Ambiguous_Result;
         return;
      end if;

      Status := Mutation_Succeeded;
   exception
      when Failure : others =>
         if Native_Path /= C_Strings.Null_Ptr then
            C_Strings.Free (Native_Path);
         end if;
         Status := (if Removed then Ambiguous_Result else IO_Failure);
         Log_Retry
           ("rmdir-spool-v2-failed", Path, 1,
            Ada.Exceptions.Exception_Name (Failure));
   end Durable_Delete_Empty_Spool_Path_Under;

   procedure Log_Retry
     (Operation : String;
      Path      : String;
      Attempt   : Positive;
      Error     : String)
   is
   begin
      Dasyure_Log.Debug_XULF
        (Context => "fs.io",
         Event   => "retry",
         Reason  => "io-error",
         File    => "src/helpers/dasyure_fs.adb",
         Line    => 1290,
         Site    => "xulf-726eca45-9bcf-41c0-a563-ec99f6386d2c",
         Extra   =>
           Dasyure_Log.Field ("operation", Operation)
           & Dasyure_Log.Field ("file-path", Path)
           & Dasyure_Log.Field ("attempt", Attempt)
           & Dasyure_Log.Field ("error", Error),
         Required_Fields => "operation,file-path,attempt,error");
   end Log_Retry;
end Dasyure_FS;
