--  One derived index file per timeline Maildir (doc/timeline-index.md).
--
--  The Maildir remains the truth: the index is a text log of the copies
--  placed, moved and removed from it, and can always be rebuilt by listing
--  the folders.  It exists so an insert or lookup does not list the whole
--  timeline.  The index is owned by one writer, the local worker; other
--  readers only consult the in-memory state under this package's gate.

with Ada.Strings.Unbounded;

with Dasyure_Maildir;
with Dasyure_Maildir_Names;

package Dasyure_Timeline_Index is
   package Maildir renames Dasyure_Maildir;
   package Names renames Dasyure_Maildir_Names;

   Header : constant String := "dasyure-timeline-index 1";
   Recent_Entries : constant Positive := 1_000;
   Idle_Seconds : constant Duration := 3_600.0;
   Default_Memory_Cap : constant Natural := 32 * 1024 * 1024;

   type Prepare_Status is
     (Prepare_Ready,
      Prepare_Needs_Rebuild,
      Prepare_IO_Error);

   --  Make the in-memory view of the timeline's index available.  A clean
   --  index is loaded when present; otherwise the caller lists the Maildir
   --  once and calls Rebuild.
   procedure Prepare
     (Storage_Root, Root : String;
      Status             : out Prepare_Status);

   --  Build index and index.clean from one complete Maildir listing and
   --  replace the cached state.
   procedure Rebuild
     (Storage_Root, Root : String;
      List               : Maildir.Listing;
      Success            : out Boolean);

   --  Before changing the timeline, remove the clean marker durably while
   --  the index exists: a stop during the change must leave an index that
   --  is not trusted until rebuilt.
   procedure Begin_Mutation
     (Storage_Root, Root : String;
      Success            : out Boolean);

   procedure Record_Place
     (Storage_Root, Root : String;
      State              : Maildir.Copy_State;
      Bucket             : String;
      Name               : Names.Copy_Name;
      Success            : out Boolean);

   procedure Record_Move
     (Storage_Root, Root : String;
      Item               : Maildir.Copy;
      To_State           : Maildir.Copy_State;
      Bucket             : String;
      Success            : out Boolean);

   procedure Record_Remove
     (Storage_Root, Root : String;
      Item               : Maildir.Copy;
      Success            : out Boolean);

   --  Close a mutation: compact the index when removed lines pass half the
   --  live copies, fsyncing it and writing the clean marker.
   procedure Finish_Mutation
     (Storage_Root, Root : String;
      Success            : out Boolean);

   --  All current copies matching the entry md5, or without one matching
   --  the object md5.  A Bloom filter that says surely absent answers
   --  without reading the index; so does the recent window.  Anything else
   --  reads the index file once, sequentially.
   procedure Find_Copies
     (Storage_Root, Root : String;
      Entry_MD5          : String := "";
      Object_MD5         : String := "";
      Copies             : out Maildir.Copy_Vectors.Vector;
      Complete           : out Boolean);

   --  Whether any current copy has this arrival.  Used to keep one arrival
   --  from holding two entries without reading the index for a new one.
   procedure Arrival_Exists
     (Storage_Root, Root : String;
      Arrival            : String;
      Exists             : out Boolean;
      Complete           : out Boolean);

   --  The lowest-numbered bucket of State with room for another copy.
   procedure Next_Bucket
     (Storage_Root, Root : String;
      State              : Maildir.Copy_State;
      Bucket             : out Ada.Strings.Unbounded.Unbounded_String;
      Complete           : out Boolean);

   --  Count of sequential index reads since start, for tests.
   function Index_Reads return Natural;

   --  Fsync every cached index still open and write its clean marker, then
   --  forget the in-memory views.  Run at a clean stop and by tests.
   procedure Checkpoint_All;

   --  Drop one cached view without checkpointing.  Used when a caller
   --  knows the files are gone (account deletion) and by tests that
   --  simulate a stop or a crash.
   procedure Forget (Storage_Root, Root : String);
   procedure Forget_Owner (Storage_Root : String);
   procedure Forget_All;

   --  Test hooks for the memory bound.
   procedure Set_Memory_Cap (Bytes : Natural);
   function Cached_Bytes return Natural;
   function Cached_Timelines return Natural;
end Dasyure_Timeline_Index;
