with Stabbypossum_String_Helpers;

package Stabbypossum_FS_Helpers
  with SPARK_Mode
is
   pragma Pure;

   IO_Attempts : constant Positive := 3;

   type Text_Write_Mode is (Preserve_Exact, Append_Final_LF);

   type Search_State is (Search_Idle, Search_Active);

   --  Ada.Directories is an impure boundary.  Native entry kinds are mapped
   --  to this small value domain before a directory entry may reach a storage
   --  callback, so the security decision itself remains proofable in SPARK.
   type Filesystem_Entry_Kind is
     (Entry_Ordinary_File, Entry_Directory, Entry_Special_File);

   --  Result of a native metadata probe after errno classification.  Missing
   --  is deliberately restricted to the two POSIX errors which prove that
   --  either the named entry or one of its path components does not exist.
   --  Permission, transport, stale-handle and every unknown failure remain
   --  indeterminate and therefore cannot be interpreted as an empty store.
   type Path_Probe_Status is
     (Probe_Present, Probe_Missing, Probe_Indeterminate);

   Posix_ENOENT  : constant Integer := 2;
   Posix_ENOTDIR : constant Integer := 20;

   function Classify_Path_Probe
     (Succeeded : Boolean;
      Error     : Integer) return Path_Probe_Status
     with
       Global => null,
       Post =>
         (if Succeeded then
            Classify_Path_Probe'Result = Probe_Present
          elsif Error = Posix_ENOENT or else Error = Posix_ENOTDIR then
            Classify_Path_Probe'Result = Probe_Missing
          else
            Classify_Path_Probe'Result = Probe_Indeterminate);

   function Probe_Is_Definitive (Status : Path_Probe_Status) return Boolean
     with
       Global => null,
       Post =>
         Probe_Is_Definitive'Result = (Status /= Probe_Indeterminate);

   function Probe_May_Be_Treated_As_Missing
     (Status : Path_Probe_Status) return Boolean
     with
       Global => null,
       Post =>
         Probe_May_Be_Treated_As_Missing'Result =
           (Status = Probe_Missing);

   --  Migration handoff model. A source is retired only after the destination
   --  has been durably confirmed. Under that precondition the observable
   --  namespace can be source-only, both, or destination-only, never neither.
   type Migration_Handoff_State is
     (Migration_No_File,
      Migration_Source_Only,
      Migration_Both,
      Migration_Destination_Only);

   function Migration_Source_Can_Retire
     (Destination_Durable : Boolean) return Boolean
     with
       Global => null,
       Post =>
         Migration_Source_Can_Retire'Result = Destination_Durable;

   function Migration_Handoff_Observation
     (Destination_Durable : Boolean;
      Source_Retired      : Boolean) return Migration_Handoff_State
     with
       Global => null,
       Pre => not Source_Retired or else Destination_Durable,
       Post =>
         Migration_Handoff_Observation'Result /= Migration_No_File
         and then
         (if Source_Retired then
            Migration_Handoff_Observation'Result =
              Migration_Destination_Only
          elsif Destination_Durable then
            Migration_Handoff_Observation'Result = Migration_Both
          else
            Migration_Handoff_Observation'Result = Migration_Source_Only);

   type Directory_Entry_Decision is
     (Accept_Ordinary_File, Skip_Dot_Entry, Skip_Non_File,
      Reject_Unsafe_Name);

   Max_Immediate_Entry_Name_Bytes : constant Positive := 255;

   function Is_Safe_Immediate_Entry_Name (Name : String) return Boolean
     with
       Global => null,
       Post =>
         (if Is_Safe_Immediate_Entry_Name'Result then
            Name'Length > 0
            and then Name'Length <= Max_Immediate_Entry_Name_Bytes
            and then Name /= "."
            and then Name /= "..");

   function Classify_Immediate_Entry
     (Name : String;
      Kind : Filesystem_Entry_Kind) return Directory_Entry_Decision
     with
       Global => null,
       Post =>
         (case Classify_Immediate_Entry'Result is
             when Accept_Ordinary_File =>
               Kind = Entry_Ordinary_File
               and then Is_Safe_Immediate_Entry_Name (Name),
             when Skip_Dot_Entry => Name = "." or else Name = "..",
             when Skip_Non_File =>
               Kind /= Entry_Ordinary_File
               and then Is_Safe_Immediate_Entry_Name (Name),
             when Reject_Unsafe_Name =>
               Name /= "."
               and then Name /= ".."
               and then not Is_Safe_Immediate_Entry_Name (Name));

   Empty_Search_State : constant Search_State := Search_Idle;

   function Search_Can_Start (State : Search_State) return Boolean
     with
       Global => null,
       Post => Search_Can_Start'Result = (State = Search_Idle);

   function Search_State_After_Start return Search_State
     with
       Global => null,
       Post => Search_State_After_Start'Result = Search_Active;

   function Search_State_After_End return Search_State
     with
       Global => null,
       Post => Search_State_After_End'Result = Empty_Search_State;

   function Search_Can_Read (State : Search_State) return Boolean
     with
       Global => null,
       Post => Search_Can_Read'Result = (State = Search_Active);

   function Search_Needs_End (State : Search_State) return Boolean
     with
       Global => null,
       Post => Search_Needs_End'Result = (State = Search_Active);

   --  "<path>.<writer>.tmp": the file a write prepares before renaming
   --  it over Path.  Writer is unique to the task and the write, so two
   --  tasks writing one file at once never share the file they prepare.
   function Temp_Path (Path : String; Writer : String) return String
     with
       Global => null,
       Pre =>
         Path'Length > 0
         and then Writer'Length <= 64
         and then Path'Length <= Positive'Last - 69,
       Post =>
         Temp_Path'Result'Length = Path'Length + Writer'Length + 5
         and then
           Temp_Path'Result
             (Temp_Path'Result'Last - 3 .. Temp_Path'Result'Last) = ".tmp";

   function Is_Absolute_Path (Path : String) return Boolean
     with
       Global => null,
       Post =>
         Is_Absolute_Path'Result =
           (Path'Length > 0 and then Path (Path'First) = '/');

   function Has_Parent_Directory_Reference (Path : String) return Boolean
     with
       Global => null,
       Post =>
         (if Path'Length = 0 then
            not Has_Parent_Directory_Reference'Result);

   function Is_Normalized_Root (Root : String) return Boolean
     with
       Global => null,
       Post =>
         (if Is_Normalized_Root'Result then
            Is_Absolute_Path (Root)
            and then not Has_Parent_Directory_Reference (Root)
            and then
              (Root'Length = 1 or else Root (Root'Last) /= '/'));

   function Path_Within_Root (Root, Path : String) return Boolean
     with
       Global => null,
       Pre => Root'Length <= Positive'Last - 1,
       Post =>
         (if Path_Within_Root'Result then
            Is_Normalized_Root (Root)
            and then Is_Absolute_Path (Path)
            and then not Has_Parent_Directory_Reference (Path)
            and then
              (Root = "/"
               or else Path = Root
               or else
                 (Path'Length > Root'Length
                  and then Stabbypossum_String_Helpers.Starts_With (Path, Root)
                  and then Path (Path'First + Root'Length) = '/')));

   function Retry_After_Failure
     (Attempt      : Positive;
      Max_Attempts : Positive := IO_Attempts) return Boolean
     with
       Global => null,
       Post => Retry_After_Failure'Result = (Attempt < Max_Attempts);

   function Mutex_Can_Acquire_Free (Busy : Boolean) return Boolean
     with
       Global => null,
       Post => Mutex_Can_Acquire_Free'Result = not Busy;

   function Mutex_Can_Acquire_Reentrant
     (Busy     : Boolean;
      Is_Owner : Boolean) return Boolean
     with
       Global => null,
       Post => Mutex_Can_Acquire_Reentrant'Result = (Busy and then Is_Owner);

   function Mutex_Depth_After_Free_Acquire return Natural
     with
       Global => null,
       Post => Mutex_Depth_After_Free_Acquire'Result = 1;

   function Mutex_Depth_After_Reentrant_Acquire
     (Depth : Natural) return Natural
     with
       Global => null,
       Pre => Depth < Natural'Last,
       Post => Mutex_Depth_After_Reentrant_Acquire'Result = Depth + 1;

   function Mutex_Can_Release
     (Depth    : Natural;
      Is_Owner : Boolean) return Boolean
     with
       Global => null,
       Post => Mutex_Can_Release'Result = (Depth > 0 and then Is_Owner);

   function Mutex_Depth_After_Release
     (Depth    : Natural;
      Is_Owner : Boolean) return Natural
     with
       Global => null,
       Post =>
         Mutex_Depth_After_Release'Result =
           (if Depth > 0 and then Is_Owner then Depth - 1 else Depth);

   function Mutex_Busy_After_Release
     (Busy     : Boolean;
      Depth    : Natural;
      Is_Owner : Boolean) return Boolean
     with
       Global => null,
       Post =>
         Mutex_Busy_After_Release'Result =
           (if Depth > 0 and then Is_Owner and then Depth - 1 = 0
            then False
            else Busy);

   type Atomic_Replace_Outcome is
     (Old_Target_Retained, New_Target_Published, No_Target);

   type Atomic_Overwrite_Phase is (Before_Rename, After_Rename);

   --  Observable-state model for replacing an existing target with one
   --  native atomic rename.  Before the syscall the old file is visible;
   --  after it, either the new file is visible or the failed syscall has
   --  retained the old one.  No observable overwrite phase has No_Target.
   function Atomic_Overwrite_Observation
     (Phase            : Atomic_Overwrite_Phase;
      Rename_Succeeded : Boolean) return Atomic_Replace_Outcome
     with
       Global => null,
       Post =>
         Atomic_Overwrite_Observation'Result /= No_Target
         and then
           (if Phase = Before_Rename or else not Rename_Succeeded then
              Atomic_Overwrite_Observation'Result = Old_Target_Retained
            else
              Atomic_Overwrite_Observation'Result = New_Target_Published);

   --  Pure model of one native atomic rename.  There is deliberately no
   --  "delete old target" transition: when an overwrite starts with a visible
   --  target, both success and failure leave a visible target at the canonical
   --  path.
   function Atomic_Replace_Result
     (Target_Existed   : Boolean;
      Rename_Succeeded : Boolean) return Atomic_Replace_Outcome
     with
       Global => null,
       Post =>
         (if Rename_Succeeded then
            Atomic_Replace_Result'Result = New_Target_Published
          elsif Target_Existed then
            Atomic_Replace_Result'Result = Old_Target_Retained
          else
            Atomic_Replace_Result'Result = No_Target);

   function Target_Exists_After
     (Outcome : Atomic_Replace_Outcome) return Boolean
     with
       Global => null,
       Post =>
         Target_Exists_After'Result = (Outcome /= No_Target);

   function Existing_Target_Is_Preserved
     (Target_Existed   : Boolean;
      Rename_Succeeded : Boolean) return Boolean
     with
       Global => null,
       Post =>
         Existing_Target_Is_Preserved'Result =
           (not Target_Existed
            or else Target_Exists_After
              (Atomic_Replace_Result
                 (Target_Existed, Rename_Succeeded)));

   function Atomic_Overwrite_Is_Old_Or_New
     (Phase            : Atomic_Overwrite_Phase;
      Rename_Succeeded : Boolean) return Boolean
     with
       Global => null,
       Post =>
         Atomic_Overwrite_Is_Old_Or_New'Result
         and then
           (Atomic_Overwrite_Observation (Phase, Rename_Succeeded) =
              Old_Target_Retained
            or else
            Atomic_Overwrite_Observation (Phase, Rename_Succeeded) =
              New_Target_Published);

   function Text_Write_Appends_Final_LF
     (Mode : Text_Write_Mode) return Boolean
     with
       Global => null,
       Post =>
         Text_Write_Appends_Final_LF'Result = (Mode = Append_Final_LF);

   function Text_Write_Preserves_Exact
     (Mode : Text_Write_Mode) return Boolean
     with
       Global => null,
       Post =>
         Text_Write_Preserves_Exact'Result =
           (not Text_Write_Appends_Final_LF (Mode));
end Stabbypossum_FS_Helpers;
