package body Stabbypossum_FS_Helpers
  with SPARK_Mode
is
   function Classify_Path_Probe
     (Succeeded : Boolean;
      Error     : Integer) return Path_Probe_Status
   is
   begin
      if Succeeded then
         return Probe_Present;
      elsif Error = Posix_ENOENT or else Error = Posix_ENOTDIR then
         return Probe_Missing;
      else
         return Probe_Indeterminate;
      end if;
   end Classify_Path_Probe;

   function Probe_Is_Definitive (Status : Path_Probe_Status) return Boolean is
   begin
      return Status /= Probe_Indeterminate;
   end Probe_Is_Definitive;

   function Probe_May_Be_Treated_As_Missing
     (Status : Path_Probe_Status) return Boolean
   is
   begin
      return Status = Probe_Missing;
   end Probe_May_Be_Treated_As_Missing;

   function Migration_Source_Can_Retire
     (Destination_Durable : Boolean) return Boolean
   is
   begin
      return Destination_Durable;
   end Migration_Source_Can_Retire;

   function Migration_Handoff_Observation
     (Destination_Durable : Boolean;
      Source_Retired      : Boolean) return Migration_Handoff_State
   is
   begin
      if Source_Retired and then not Destination_Durable then
         --  This state is excluded by the public precondition.  Keeping it in
         --  the executable model makes the forbidden "neither pathname"
         --  observation explicit rather than hiding it in the type domain.
         return Migration_No_File;
      elsif Source_Retired then
         return Migration_Destination_Only;
      elsif Destination_Durable then
         return Migration_Both;
      else
         return Migration_Source_Only;
      end if;
   end Migration_Handoff_Observation;

   function Is_Safe_Immediate_Entry_Name (Name : String) return Boolean is
   begin
      if Name'Length = 0
        or else Name'Length > Max_Immediate_Entry_Name_Bytes
        or else Name = "."
        or else Name = ".."
      then
         return False;
      end if;

      for Ch of Name loop
         if Ch = '/'
           or else Character'Pos (Ch) < 32
           or else Character'Pos (Ch) = 127
         then
            return False;
         end if;
      end loop;

      return True;
   end Is_Safe_Immediate_Entry_Name;

   function Classify_Immediate_Entry
     (Name : String;
      Kind : Filesystem_Entry_Kind) return Directory_Entry_Decision
   is
   begin
      if Name = "." or else Name = ".." then
         return Skip_Dot_Entry;
      elsif not Is_Safe_Immediate_Entry_Name (Name) then
         return Reject_Unsafe_Name;
      elsif Kind /= Entry_Ordinary_File then
         return Skip_Non_File;
      else
         return Accept_Ordinary_File;
      end if;
   end Classify_Immediate_Entry;

   function Search_Can_Start (State : Search_State) return Boolean is
   begin
      return State = Search_Idle;
   end Search_Can_Start;

   function Search_State_After_Start return Search_State is
   begin
      return Search_Active;
   end Search_State_After_Start;

   function Search_State_After_End return Search_State is
   begin
      return Empty_Search_State;
   end Search_State_After_End;

   function Search_Can_Read (State : Search_State) return Boolean is
   begin
      return State = Search_Active;
   end Search_Can_Read;

   function Search_Needs_End (State : Search_State) return Boolean is
   begin
      return State = Search_Active;
   end Search_Needs_End;

   function Temp_Path (Path : String; Writer : String) return String is
   begin
      declare
         Result : String (1 .. Path'Length + Writer'Length + 5) :=
           (others => '.');
      begin
         for Index in Path'Range loop
            Result (Index - Path'First + 1) := Path (Index);
         end loop;
         for Index in Writer'Range loop
            Result (Path'Length + 2 + (Index - Writer'First)) :=
              Writer (Index);
         end loop;
         Result (Result'Last - 3 .. Result'Last) := ".tmp";
         return Result;
      end;
   end Temp_Path;

   function Is_Absolute_Path (Path : String) return Boolean is
   begin
      return Path'Length > 0 and then Path (Path'First) = '/';
   end Is_Absolute_Path;

   function Has_Parent_Directory_Reference (Path : String) return Boolean is
   begin
      if Path'Length = 0 then
         return False;
      end if;

      for Index in Path'Range loop
         if Path (Index) = '.'
           and then Index < Path'Last
           and then Path (Index + 1) = '.'
         then
            declare
               Before_OK : constant Boolean :=
                 Index = Path'First or else Path (Index - 1) = '/';
               After_OK : constant Boolean :=
                 Index + 1 = Path'Last or else Path (Index + 2) = '/';
            begin
               if Before_OK and then After_OK then
                  return True;
               end if;
            end;
         end if;
      end loop;

      return False;
   end Has_Parent_Directory_Reference;

   function Is_Normalized_Root (Root : String) return Boolean is
   begin
      return Is_Absolute_Path (Root)
        and then not Has_Parent_Directory_Reference (Root)
        and then (Root'Length = 1 or else Root (Root'Last) /= '/');
   end Is_Normalized_Root;

   function Path_Within_Root (Root, Path : String) return Boolean is
   begin
      if not Is_Normalized_Root (Root)
        or else not Is_Absolute_Path (Path)
        or else Has_Parent_Directory_Reference (Path)
      then
         return False;
      end if;

      if Root = "/" or else Path = Root then
         return True;
      end if;

      return Path'Length > Root'Length
        and then Stabbypossum_String_Helpers.Starts_With (Path, Root)
        and then Path (Path'First + Root'Length) = '/';
   end Path_Within_Root;

   function Retry_After_Failure
     (Attempt      : Positive;
      Max_Attempts : Positive := IO_Attempts) return Boolean
   is
   begin
      return Attempt < Max_Attempts;
   end Retry_After_Failure;

   function Mutex_Can_Acquire_Free (Busy : Boolean) return Boolean is
   begin
      return not Busy;
   end Mutex_Can_Acquire_Free;

   function Mutex_Can_Acquire_Reentrant
     (Busy     : Boolean;
      Is_Owner : Boolean) return Boolean
   is
   begin
      return Busy and then Is_Owner;
   end Mutex_Can_Acquire_Reentrant;

   function Mutex_Depth_After_Free_Acquire return Natural is
   begin
      return 1;
   end Mutex_Depth_After_Free_Acquire;

   function Mutex_Depth_After_Reentrant_Acquire
     (Depth : Natural) return Natural
   is
   begin
      return Depth + 1;
   end Mutex_Depth_After_Reentrant_Acquire;

   function Mutex_Can_Release
     (Depth    : Natural;
      Is_Owner : Boolean) return Boolean
   is
   begin
      return Depth > 0 and then Is_Owner;
   end Mutex_Can_Release;

   function Mutex_Depth_After_Release
     (Depth    : Natural;
      Is_Owner : Boolean) return Natural
   is
   begin
      if Mutex_Can_Release (Depth, Is_Owner) then
         return Depth - 1;
      end if;

      return Depth;
   end Mutex_Depth_After_Release;

   function Mutex_Busy_After_Release
     (Busy     : Boolean;
      Depth    : Natural;
      Is_Owner : Boolean) return Boolean
   is
   begin
      if Mutex_Can_Release (Depth, Is_Owner)
        and then Mutex_Depth_After_Release (Depth, Is_Owner) = 0
      then
         return False;
      end if;

      return Busy;
   end Mutex_Busy_After_Release;

   function Atomic_Replace_Result
     (Target_Existed   : Boolean;
      Rename_Succeeded : Boolean) return Atomic_Replace_Outcome
   is
   begin
      if Rename_Succeeded then
         return New_Target_Published;
      elsif Target_Existed then
         return Old_Target_Retained;
      else
         return No_Target;
      end if;
   end Atomic_Replace_Result;

   function Atomic_Overwrite_Observation
     (Phase            : Atomic_Overwrite_Phase;
      Rename_Succeeded : Boolean) return Atomic_Replace_Outcome
   is
   begin
      if Phase = Before_Rename or else not Rename_Succeeded then
         return Old_Target_Retained;
      else
         return New_Target_Published;
      end if;
   end Atomic_Overwrite_Observation;

   function Target_Exists_After
     (Outcome : Atomic_Replace_Outcome) return Boolean
   is
   begin
      return Outcome /= No_Target;
   end Target_Exists_After;

   function Existing_Target_Is_Preserved
     (Target_Existed   : Boolean;
      Rename_Succeeded : Boolean) return Boolean
   is
   begin
      return
        not Target_Existed
        or else Target_Exists_After
          (Atomic_Replace_Result (Target_Existed, Rename_Succeeded));
   end Existing_Target_Is_Preserved;

   function Atomic_Overwrite_Is_Old_Or_New
     (Phase            : Atomic_Overwrite_Phase;
      Rename_Succeeded : Boolean) return Boolean
   is
      Observation : constant Atomic_Replace_Outcome :=
        Atomic_Overwrite_Observation (Phase, Rename_Succeeded);
   begin
      return
        Observation = Old_Target_Retained
        or else Observation = New_Target_Published;
   end Atomic_Overwrite_Is_Old_Or_New;

   function Text_Write_Appends_Final_LF
     (Mode : Text_Write_Mode) return Boolean
   is
   begin
      return Mode = Append_Final_LF;
   end Text_Write_Appends_Final_LF;

   function Text_Write_Preserves_Exact
     (Mode : Text_Write_Mode) return Boolean
   is
   begin
      return not Text_Write_Appends_Final_LF (Mode);
   end Text_Write_Preserves_Exact;
end Stabbypossum_FS_Helpers;
