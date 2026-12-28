with Ada.Calendar;
with Ada.Directories;
with Ada.Finalization;
with Ada.Strings.Unbounded;
with Dasyure_FS_Helpers;

package Dasyure_FS is
   IO_Attempts : constant Positive := 3;
   IO_Retry_Delay : constant Duration := 0.10;
   Mutex_Timeout : constant Duration := 0.5;
   --  Whoever holds the keystore may be opening a wallet, which derives
   --  its key from the password: close to two seconds, by design.  Half
   --  a second three times gave up on a signer queued behind one open,
   --  and the request went out signed with nothing.
   Keystore_Mutex_Timeout : constant Duration := 10.0;

   type Mutation_Status is
     (Mutation_Succeeded,
      Source_Missing,
      Target_Exists,
      Directory_Not_Empty,
      Invalid_Path,
      IO_Failure,
      Ambiguous_Result);

   --  Storage mutations of one path are serialised; mutations of
   --  different paths are not.  The holder of Path may take it again;
   --  Release gives back one take.
   function Try_Acquire
     (Path      : String;
      Operation : String := "filesystem-mutation";
      Timeout   : Duration := Mutex_Timeout) return Boolean;
   procedure Acquire
     (Path      : String;
      Operation : String := "filesystem-mutation");
   procedure Release (Path : String);

   --  Keystore operations use a disjoint namespace and must not stall user
   --  storage mutations while keys are opened, decrypted, or closed.
   function Try_Acquire_Keystore
     (Operation : String := "keystore-mutation";
      Timeout   : Duration := Keystore_Mutex_Timeout) return Boolean;
   procedure Acquire_Keystore
     (Operation : String := "keystore-mutation");
   procedure Release_Keystore;

   function Path_Allowed (Root, Path : String) return Boolean;

   --  Compatibility-shaped operations keep all filesystem effects behind this
   --  package while callers are migrated to stronger explicitly-rooted forms.
   --  Paths are still required to be normalized absolute paths and every
   --  mutation is serialized and all operations are retried here. Reads and
   --  directory scans remain concurrent; atomic replacement keeps them safe
   --  from partially written files without turning the process into one
   --  global I/O lane.
   function Exists (Path : String) return Boolean;
   function Modification_Time (Path : String) return Ada.Calendar.Time;
   function Size (Path : String) return Ada.Directories.File_Size;
   --  Size for a response sent from disk: 0 when it cannot be read (gone
   --  since it was looked at; the open then answers 404).
   function Served_Size (Path : String) return Natural;
   procedure Create_Path (Path : String);
   procedure Delete_File (Path : String);
   procedure Delete_Directory (Path : String);
   procedure Delete_Tree (Path : String);
   procedure Rename (Source, Target : String);
   procedure Copy_File (Source, Target : String);

   subtype Directory_Entry_Type is Ada.Directories.Directory_Entry_Type;
   type Search_Type is new Ada.Finalization.Limited_Controlled with private;
   procedure Start_Search
     (Search    : in out Search_Type;
      Directory : String;
      Pattern   : String;
      Filter    : Ada.Directories.Filter_Type := [others => True]);
   function More_Entries (Search : Search_Type) return Boolean;
   procedure Get_Next_Entry
     (Search          : in out Search_Type;
      Directory_Entry : out Directory_Entry_Type);
   procedure End_Search (Search : in out Search_Type);

   function Exists_Under (Root, Path : String) return Boolean;
   subtype Path_Probe_Status is Dasyure_FS_Helpers.Path_Probe_Status;
   Probe_Present       : constant Path_Probe_Status :=
     Dasyure_FS_Helpers.Probe_Present;
   Probe_Missing       : constant Path_Probe_Status :=
     Dasyure_FS_Helpers.Probe_Missing;
   Probe_Indeterminate : constant Path_Probe_Status :=
     Dasyure_FS_Helpers.Probe_Indeterminate;
   --  Fail-closed metadata probe. Only native ENOENT/ENOTDIR map to Missing;
   --  every other failure is returned as Indeterminate after bounded retry.
   function Probe_Path_Under (Root, Path : String) return Path_Probe_Status;
   function Touch_File_Under (Root, Path : String) return Boolean;
   procedure Map_Immediate_Subdirectories_Under
     (Root    : String;
      Process : not null access procedure (Path : String));
   function Scan_Immediate_Subdirectories_Under
     (Root    : String;
      Process : not null access procedure (Path : String)) return Boolean;
   subtype Filesystem_Entry_Kind is
     Dasyure_FS_Helpers.Filesystem_Entry_Kind;
   --  Fail-closed enumeration for storage protocols that must account for
   --  every immediate directory entry, including unexpected directories and
   --  special files.  Path and Name have already passed the common rooted
   --  path/name boundary before Process is invoked.
   function Scan_Immediate_Entries_Under
     (Root    : String;
      Process : not null access procedure
        (Path : String; Name : String; Kind : Filesystem_Entry_Kind))
      return Boolean;
   procedure Map_Immediate_Files_Under
     (Root    : String;
      Process : not null access procedure (Path : String));
   --  Fail-closed directory traversal for storage protocols.  Unlike the
   --  compatibility Map procedure, False means the enumeration did not run
   --  to completion and callers must not interpret the partial result as a
   --  complete view of durable state.
   function Scan_Immediate_Files_Under
     (Root    : String;
      Process : not null access procedure (Path : String)) return Boolean;
   --  The names in Root as readdir gives them, without a stat each: for
   --  folders whose entries are files by construction, such as a timeline
   --  Maildir's, where reading thousands of names must not cost thousands
   --  of NFS round trips.  False when the listing did not complete.
   function Scan_Names_Under
     (Root    : String;
      Process : not null access procedure (Name : String)) return Boolean;
   --  Byte-preserving read for images and other non-text assets.  The
   --  returned String is an octet container; no decoding is performed.
   function Read_Raw_File_Under (Root, Path : String) return String;
   --  Whether the file holds Needle, read 64 KiB at a time: a scan of a
   --  folder for the files that name something never holds a whole file
   --  (a task keeps the largest space its secondary stack ever took).
   --  False when the file cannot be read; Readable says which.  A file
   --  gone since it was listed is readable and holds nothing: a race.
   function Contains_Under
     (Root, Path : String;
      Needle     : String;
      Readable   : out Boolean) return Boolean;

   type Needle_List is
     array (Positive range <>) of Ada.Strings.Unbounded.Unbounded_String;

   --  The same for several needles in one read of the file: True when it
   --  holds any of them.
   function Contains_Any_Under
     (Root, Path : String;
      Needles    : Needle_List;
      Readable   : out Boolean) return Boolean;
   --  Bounded byte-preserving prefix read for format sniffing.  This never
   --  materializes the complete file when only a fixed magic header is needed.
   function Read_Raw_Prefix_Under
     (Root, Path : String;
      Maximum    : Positive) return String;
   --  Run one checked in-place transformation of a file no other task can
   --  reach yet, a fresh upload, outside the storage mutation gate: an image
   --  conversion takes seconds, and every other write in the process waited
   --  on it until one gave up.  Transform is invoked exactly once: arbitrary
   --  transformations are not assumed to be safely retryable.
   function Transform_Private_File_Under
     (Root, Path : String;
      Transform  : not null access function (Path : String) return Boolean)
      return Boolean;
   function Read_Text_File_Under (Root, Path : String) return String;
   --  Read_Text_File_Under with Root the file's own folder: what the
   --  modules that read a file they named each wrote for themselves.
   function Read_Text_File (Path : String) return String;
   type Bounded_Read_Status is
     (Read_Succeeded, Read_Too_Large, Read_Not_Found, Read_Failed);
   procedure Read_Exact_File_Under
     (Root       : String;
      Path       : String;
      Maximum    : Positive;
      Value      : out Ada.Strings.Unbounded.Unbounded_String;
      Status     : out Bounded_Read_Status);
   procedure Read_Exact_File_Under
     (Root    : String;
      Path    : String;
      Value   : out Ada.Strings.Unbounded.Unbounded_String;
      Success : out Boolean);
   function Write_Text_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := True) return Boolean;
   -- Like Write_Text_File_Under, but the temporary file is chmod'd to
   -- owner-only (0600) before the atomic rename into place, so the target
   -- path is never briefly world/group-readable. For private key material
   -- and anything else that must never be readable by another local
   -- account.
   function Write_Secret_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := True) return Boolean;
   --  The same, for a file built on the heap: written from where it is,
   --  never copied whole onto the caller's secondary stack.
   function Write_Secret_File_Under
     (Root      : String;
      Path      : String;
      Value     : Ada.Strings.Unbounded.Unbounded_String;
      Overwrite : Boolean := True) return Boolean;
   function Write_Exact_Text_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := True) return Boolean;
   --  Durable variants are intended for control/state protocols.  They sync
   --  the completed file and containing directory before reporting success.
   function Write_Durable_Exact_Text_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := False) return Boolean;
   --  Durable exact atomic replacement for ordinary application storage.
   --  Unlike Write_Durable_Exact_Text_File_Under this uses the storage
   --  mutation domain and is not restricted to Root/spool.
   function Write_Durable_Exact_Storage_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := True) return Boolean;
   --  Confirm an already materialized ordinary-storage file and its directory
   --  are durable before a migration may retire its independent source.
   function Sync_Storage_File_Under (Root, Path : String) return Boolean;
   --  Same durability barrier, confined to spool-v2 and its isolated gate.
   function Sync_Spool_File_Under (Root, Path : String) return Boolean;
   --  Publish one new ordinary-storage file without ever replacing an
   --  existing target.  The typed result distinguishes a durable collision
   --  from an I/O failure or a post-publication ambiguous outcome.
   procedure Write_Durable_New_Storage_File_Under
     (Root   : String;
      Path   : String;
      Value  : String;
      Status : out Mutation_Status);
   function Write_Raw_File_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      Overwrite : Boolean := True) return Boolean;
   function Write_Raw_File_Range_Under
     (Root      : String;
      Path      : String;
      Value     : String;
      First     : Natural;
      Last      : Natural;
      Overwrite : Boolean := True) return Boolean;
   --  Write a byte-exact view of Value without first materializing a String
   --  slice.  First = Last = 0 denotes an empty Value.
   function Copy_File_Under
     (Source_Root : String;
      Source_Path : String;
      Target_Root : String;
      Target_Path : String;
      Overwrite   : Boolean := True) return Boolean;
   function Append_Line_Under
     (Root  : String;
      Path  : String;
      Value : String) return Boolean;
   --  Append one line to an existing ordinary storage file without
   --  rewriting it or syncing it.  Used by the timeline index, which is
   --  derived state and can be rebuilt if a crash loses its tail.
   function Append_Storage_Line_Under
     (Root  : String;
      Path  : String;
      Value : String) return Boolean;
   --  Visit every line of an ordinary storage file one at a time.
   procedure For_Each_Line_Under
     (Root, Path : String;
      Process    : not null access procedure
        (Line : String; Continue : out Boolean);
      Complete   : out Boolean);
   function Delete_Line_Under
     (Root  : String;
      Path  : String;
      Value : String) return Boolean;
   function Delete_File_Under (Root, Path : String) return Boolean;
   --  Keystore deletion stays within the keystore mutation domain so key
   --  maintenance cannot serialize unrelated storage or spool work.
   function Delete_Keystore_File_Under
     (Root, Path : String) return Boolean;
   function Rename_Under (Root, Source, Target : String) return Boolean;
   function Durable_Delete_File_Under
     (Root, Path : String) return Boolean;
   --  Durable deletion outside the isolated spool mutation domain.  This is
   --  used only to retire legacy queue files after an imported control file
   --  is durable; ordinary storage operations continue to use the storage
   --  mutation gate.
   function Durable_Delete_Storage_File_Under
     (Root, Path : String) return Boolean;
   function Durable_Rename_Under
     (Root, Source, Target : String) return Boolean;
   --  The same rename for ordinary storage, never replacing Target: a
   --  timeline Maildir moves a copy from tmp/ into its state folder, or
   --  from one state folder into another, by this one step.
   function Durable_Rename_Storage_Under
     (Root, Source, Target : String) return Boolean;
   --  Atomic durable replacement of Target by an already written Source
   --  file, both in ordinary storage.  Used by the timeline index to put
   --  index.new over index without a window in which index is missing.
   function Durable_Replace_Storage_File_Under
     (Root, Source, Target : String) return Boolean;
   function Create_Path_Under (Root, Path : String) return Boolean;
   function Durable_Create_Path_Under
     (Root, Path : String) return Boolean;
   --  Durable directory creation in the ordinary storage mutation domain.
   --  Unlike Durable_Create_Path_Under this does not admit spool paths and
   --  never acquires the spool gate.
   function Durable_Create_Storage_Path_Under
     (Root, Path : String) return Boolean;

   --  Schema-2 spool mutations are typed because a caller must distinguish a
   --  definite precondition failure from an outcome that became ambiguous
   --  after an NFS-visible namespace mutation.  All paths are restricted to
   --  Root/spool-v2 and use the isolated spool mutation gate.
   procedure Durable_Create_Spool_Path_Under
     (Root   : String;
      Path   : String;
      Status : out Mutation_Status);
   procedure Write_Durable_New_Spool_File_Under
     (Root   : String;
      Path   : String;
      Value  : String;
      Status : out Mutation_Status);
   procedure Durable_Rename_No_Replace_Under
     (Root   : String;
      Source : String;
      Target : String;
      Status : out Mutation_Status);
   procedure Durable_Replace_Exact_Spool_File_Under
     (Root       : String;
      Path       : String;
      Generation : String;
      Value      : String;
      Status     : out Mutation_Status);
   procedure Durable_Unlink_Spool_File_Under
     (Root   : String;
      Path   : String;
      Status : out Mutation_Status);
   --  The one way a spool control changes state.  The state is the folder
   --  the file is in, and the file is in one folder at every instant:
   --  a new content, when there is one, replaces the old in place by one
   --  rename (the state does not change), and then one rename into the
   --  target folder, which never overwrites, is the transition.
   procedure Durable_Move_Spool_File_Under
     (Root       : String;
      Source     : String;
      Target     : String;
      Generation : String;
      Value      : String;
      Status     : out Mutation_Status);
   procedure Durable_Delete_Empty_Spool_Path_Under
     (Root   : String;
      Path   : String;
      Status : out Mutation_Status);

   procedure Log_Retry
     (Operation : String;
      Path      : String;
      Attempt   : Positive;
      Error     : String);

private
   type Search_Type is new Ada.Finalization.Limited_Controlled with record
      Native    : Ada.Directories.Search_Type;
      State     : Dasyure_FS_Helpers.Search_State :=
        Dasyure_FS_Helpers.Empty_Search_State;
      Directory : Ada.Strings.Unbounded.Unbounded_String;
   end record;
   overriding procedure Finalize (Search : in out Search_Type);
end Dasyure_FS;
