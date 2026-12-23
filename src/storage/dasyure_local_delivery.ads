with Ada.Calendar;
with Ada.Strings.Unbounded;

with Dasyure_JSON;

with Dasyure_Local_Delivery_Helpers;
with Dasyure_Object_Keys;
with Dasyure_Server_Config;
with Dasyure_Storage;
private with Ada.Containers.Vectors;
private with Dasyure_Maildir;

package Dasyure_Local_Delivery is
   subtype Timeline_Kind is
     Dasyure_Local_Delivery_Helpers.Timeline_Kind;
   subtype Projection_Kind is
     Dasyure_Local_Delivery_Helpers.Projection_Kind;
   subtype Mutation_Operation is
     Dasyure_Local_Delivery_Helpers.Mutation_Operation;

   Federated_Timeline : constant Timeline_Kind :=
     Dasyure_Local_Delivery_Helpers.Federated_Timeline;
   Home_Timeline : constant Timeline_Kind :=
     Dasyure_Local_Delivery_Helpers.Home_Timeline;
   Notifications_Timeline : constant Timeline_Kind :=
     Dasyure_Local_Delivery_Helpers.Notifications_Timeline;
   Groups_Timeline : constant Timeline_Kind :=
     Dasyure_Local_Delivery_Helpers.Groups_Timeline;
   Authored_Timeline : constant Timeline_Kind :=
     Dasyure_Local_Delivery_Helpers.Authored_Timeline;

   Status_Projection : constant Projection_Kind :=
     Dasyure_Local_Delivery_Helpers.Status_Projection;
   Notification_Projection : constant Projection_Kind :=
     Dasyure_Local_Delivery_Helpers.Notification_Projection;

   Upsert_Operation : constant Mutation_Operation :=
     Dasyure_Local_Delivery_Helpers.Upsert_Operation;
   Delete_Operation : constant Mutation_Operation :=
     Dasyure_Local_Delivery_Helpers.Delete_Operation;

   subtype Counter_Delta_Kind is
     Dasyure_Local_Delivery_Helpers.Counter_Delta_Kind;
   No_Counter : constant Counter_Delta_Kind :=
     Dasyure_Local_Delivery_Helpers.No_Counter;

   subtype Resolution_Mode is
     Dasyure_Local_Delivery_Helpers.Resolution_Mode;
   Explicit_Resolution : constant Resolution_Mode :=
     Dasyure_Local_Delivery_Helpers.Explicit_Resolution;
   Existing_Resolution : constant Resolution_Mode :=
     Dasyure_Local_Delivery_Helpers.Existing_Resolution;
   Object_Resolution : constant Resolution_Mode :=
     Dasyure_Local_Delivery_Helpers.Object_Resolution;

   type Delivery_Target is private;
   type Timeline_Mutation is private;
   type Timeline_Cursor is private;

   Max_Window_Items : constant Positive :=
     Dasyure_Local_Delivery_Helpers.Max_Window_Items;

   type Decode_Status is
     (Decode_OK,
      Invalid_Target,
      Invalid_Schema,
      Invalid_Field_Set,
      Invalid_Field_Type,
      Invalid_Target_Binding,
      Invalid_Mutation_Shape,
      Invalid_Projection_Digest,
      Decode_Operational_Error);

   type Apply_Status is
     (Mutation_Applied,
      Mutation_Replayed,
      Mutation_Stale,
      Mutation_Conflict,
      Apply_Invalid_Target,
      Apply_Invalid_Mutation,
      Journal_Not_Recovered,
      Journal_Corrupt,
      Journal_IO_Error,
      Timeline_Corrupt,
      Timeline_IO_Error);

   type Cursor_Status is
     (Cursor_Ready,
      Cursor_Invalid_Target,
      Cursor_Invalid_Secret,
      Cursor_Invalid_Wire,
      Cursor_Operational_Error);

   type Window_Status is
     (Window_Read,
      Window_Empty,
      Window_Invalid_Target,
      Window_Invalid_Cursor,
      Window_Invalid_Limit,
      Window_Corrupt,
      Window_IO_Error);

   type Notification_Clear_Status is
     (Notifications_Cleared,
      Notifications_Already_Clear,
      Notifications_Empty,
      Clear_Invalid_Target,
      Clear_Corrupt,
      Clear_IO_Error);

   type Journal_Recovery_Status is
     (Journal_Recovery_Ready,
      Journal_Recovery_Empty,
      Journal_Recovery_Invalid_Target,
      Journal_Recovery_Corrupt,
      Journal_Recovery_IO_Error,
      Journal_Recovery_Bound_Exceeded);

   type Entry_Key_Lookup_Status is
     (Entry_Key_Found,
      Entry_Key_Not_Found,
      Entry_Key_Invalid_Target,
      Entry_Key_Invalid_Identity,
      Entry_Key_Journal_Not_Recovered,
      Entry_Key_Journal_Corrupt,
      Entry_Key_Journal_IO_Error,
      --  The entry exists but is bound to another object than the one named.
      Entry_Key_Identity_Mismatch);

   type Entry_Key_Reservation_Status is
     (Entry_Key_Reserved,
      Entry_Key_Reservation_Reused,
      Entry_Key_Reservation_Invalid_Target,
      Entry_Key_Reservation_Invalid_Identity,
      Entry_Key_Reservation_Journal_Not_Recovered,
      Entry_Key_Reservation_Corrupt,
      Entry_Key_Reservation_IO_Error,
      Entry_Key_Reservation_Exhausted);

   type Live_Count_Status is
     (Live_Count_Read,
      Live_Count_Invalid_Target,
      Live_Count_Journal_Not_Recovered,
      Live_Count_Journal_Corrupt,
      Live_Count_Journal_IO_Error);

   --  These constructors are the only way to select storage.  A decoded job
   --  supplies semantic destination data; it never supplies a filesystem
   --  path to Apply or Read_Page.
   function Federated_Target
     (Config : Dasyure_Server_Config.Server_Config)
      return Delivery_Target;

   --  Once, at start, before the spool: the federated timeline of before
   --  (maildir-v1/federated) becomes the Home of the system user
   --  federated, as it is, by one rename.  True when there was nothing to
   --  move or it moved; False (logged at ERR) otherwise.
   function Move_Federated_Home
     (Config : Dasyure_Server_Config.Server_Config) return Boolean;

   function User_Target
     (User     : Dasyure_Storage.User;
      Timeline : Timeline_Kind) return Delivery_Target;

   function Is_Valid (Target : Delivery_Target) return Boolean;

   procedure Create_Mutation
     (Target          : Delivery_Target;
      Operation       : Mutation_Operation;
      Entry_Key       : String;
      Mutation_Key    : String;
      Entry_ID        : String;
      Object_ID       : String;
      Revision        : String;
      Projection_Type : Projection_Kind;
      Projection      : Dasyure_JSON.Value;
      Result          : out Timeline_Mutation;
      Status          : out Decode_Status;
      Counter_Kind    : Counter_Delta_Kind := No_Counter;
      Counter_Value   : String := "";
      Resolution      : Resolution_Mode := Explicit_Resolution);

   --  Decode the closed schema-1 data object carried by kind=local_delivery.
   --  The target's timeline must equal the duplicated timeline binding.
   procedure Decode_Mutation
     (Target : Delivery_Target;
      Data   : Dasyure_JSON.Value;
      Result : out Timeline_Mutation;
      Status : out Decode_Status);

   procedure Apply
     (Target   : Delivery_Target;
      Mutation : Timeline_Mutation;
      Status   : out Apply_Status);

   --  Cursors are opaque domain values.  The wire representation is signed
   --  with HMAC-SHA256 before its bounded JSON payload is parsed and is bound
   --  to the exact owner/timeline target.  Callers obtain Secret from the
   --  security boundary; this package never opens the keystore.
   function First_Cursor (Target : Delivery_Target) return Timeline_Cursor;

   procedure Decode_Cursor
     (Target : Delivery_Target;
      Secret : String;
      Wire   : String;
      Cursor : out Timeline_Cursor;
      Status : out Cursor_Status);

   procedure Encode_Cursor
     (Target : Delivery_Target;
      Secret : String;
      Cursor : Timeline_Cursor;
      Wire   : out Ada.Strings.Unbounded.Unbounded_String;
      Status : out Cursor_Status);

   --  Return consumer-ready projections only, newest first.  Tombstones and
   --  cleared notifications are omitted; only the files returned are
   --  opened.
   procedure Read_Window
     (Target      : Delivery_Target;
      Cursor      : Timeline_Cursor;
      Limit       : Positive;
      Items       : out Dasyure_JSON.Value;
      Next_Cursor : out Timeline_Cursor;
      Has_More    : out Boolean;
      ETag        : out Ada.Strings.Unbounded.Unbounded_String;
      Generation  : out Natural;
      Status      : out Window_Status);

   --  The names of a timeline as they were at its first window: reading
   --  and ordering them is most of what a window costs.  Windows of one
   --  answer that share a variable of this type read them once; a copy
   --  that arrives in between is not in them.
   type Timeline_Names is limited private;

   procedure Read_Window
     (Target      : Delivery_Target;
      Names       : in out Timeline_Names;
      Cursor      : Timeline_Cursor;
      Limit       : Positive;
      Items       : out Dasyure_JSON.Value;
      Next_Cursor : out Timeline_Cursor;
      Has_More    : out Boolean;
      ETag        : out Ada.Strings.Unbounded.Unbounded_String;
      Generation  : out Natural;
      Status      : out Window_Status);

   --  The live copies of Target, new and seen, whose projection Holds
   --  says yes to, as an array of {"entry_key", "entry_id", "object_id",
   --  "projection_kind"}: what a purge takes out with a delete each.
   --  Complete is False when the timeline could not be read whole.
   --  A copy whose text does not hold Needle is passed over unparsed.
   procedure Copies_Where
     (Target   : Delivery_Target;
      Holds    : not null access function
        (Projection : Dasyure_JSON.Value) return Boolean;
      Found    : out Dasyure_JSON.Value;
      Complete : out Boolean;
      Needle   : String := "");

   --  Clearing renames the notifications from new/ into cur/.
   procedure Clear_Notifications
     (Target : Delivery_Target;
      Status : out Notification_Clear_Status);

   --  The live notification a client calls Notification_ID, for a dismiss:
   --  the identity its entry is held under.  Walks the pages newest first;
   --  Window_Read when found, Window_Empty when there is none.
   procedure Find_Notification
     (Target          : Delivery_Target;
      Notification_ID : String;
      Identity        : out Ada.Strings.Unbounded.Unbounded_String;
      Status          : out Window_Status);

   --  Whether any copy of Target has this identity as both its entry and
   --  its object, live or gone.  A read-only listing, for callers outside
   --  the local worker: it does not consult or prepare the timeline index.
   function Entry_Exists_Without_Index
     (Target   : Delivery_Target;
      Identity : String) return Boolean;

   --  Ready once the timeline's Maildir can be used: a timeline moving from
   --  the earlier store is not, until its migration has finished.  Record
   --  Count is 0; Journal_Recovery_IO_Error means "not yet, try again".
   procedure Recover_Journal
     (Target       : Delivery_Target;
      Record_Count : out Natural;
      Status       : out Journal_Recovery_Status);

   --  The objects of every live entry whose earlier date, its post's or
   --  its arrival here, is before Cutoff; names are read, and only the
   --  expired copies opened.  Tombstones older than a week are removed.
   --  Complete is False when the timeline could not be read whole.
   procedure Scan_Expired
     (Target   : Delivery_Target;
      Cutoff   : Ada.Calendar.Time;
      Process  : not null access procedure (Entry_ID, Object_ID : String);
      Complete : out Boolean);

   --  False while the timeline migrates from the earlier store: its local
   --  jobs wait in the spool, in their order.
   function Ready (Target : Delivery_Target) return Boolean;

   --  Copy a timeline from the earlier store (journal, state, pages) into
   --  its Maildir, newest first; doc/timeline-maildir.md.  A migration cut
   --  short goes on where it stopped.  Once the Maildir is ready the
   --  earlier store is removed.  Complete is False when it has to be run
   --  again.
   procedure Migrate
     (Target   : Delivery_Target;
      Copies   : out Natural;
      Complete : out Boolean);

   --  Resolve the stable entry key without scanning timeline pages.  Entry_ID
   --  is preferred; Object_ID is accepted for delete commands that carry only
   --  the canonical object identity.  If both are supplied they must identify
   --  the same target-local record.
   procedure Find_Entry_Key
     (Target    : Delivery_Target;
      Entry_ID  : String;
      Object_ID : String;
      Entry_Key : out Ada.Strings.Unbounded.Unbounded_String;
      Status    : out Entry_Key_Lookup_Status);

   --  As above, also returning the object the entry is bound to: a
   --  notification is keyed by the activity, and its tombstone must name
   --  the object the record holds.
   procedure Find_Entry_Key
     (Target       : Delivery_Target;
      Entry_ID     : String;
      Object_ID    : String;
      Entry_Key    : out Ada.Strings.Unbounded.Unbounded_String;
      Bound_Object : out Ada.Strings.Unbounded.Unbounded_String;
      Status       : out Entry_Key_Lookup_Status);

   --  Suggest one stable insertion key for a new child: an entry already
   --  materialized reuses the arrival of its newest copy, and one not yet
   --  seen takes Suggested_Key. Nothing is written; the applied copy is the
   --  reservation. New producers publish without looking, naming the
   --  mutation key as the insertion key and letting Apply keep the arrival
   --  of an existing entry.
   procedure Reserve_Entry_Key
     (Target        : Delivery_Target;
      Entry_ID      : String;
      Object_ID     : String;
      Suggested_Key : String;
      Entry_Key     : out Ada.Strings.Unbounded.Unbounded_String;
      Status        : out Entry_Key_Reservation_Status);

   --  Purge/delete producers need the last applied mutation key, not merely
   --  the stable insertion key, in order to publish a strictly newer
   --  tombstone after any intervening Update.
   procedure Find_Entry_State
     (Target            : Delivery_Target;
      Entry_ID          : String;
      Object_ID         : String;
      Entry_Key         : out Ada.Strings.Unbounded.Unbounded_String;
      Last_Mutation_Key : out Ada.Strings.Unbounded.Unbounded_String;
      Status            : out Entry_Key_Lookup_Status);

   --  As above, also returning the authoritative last operation.  A found
   --  tombstone remains a valid identity/key binding but is not a live
   --  projection; purge and GC callers must inspect this value.
   procedure Find_Entry_State
     (Target            : Delivery_Target;
      Entry_ID          : String;
      Object_ID         : String;
      Entry_Key         : out Ada.Strings.Unbounded.Unbounded_String;
      Last_Mutation_Key : out Ada.Strings.Unbounded.Unbounded_String;
      Last_Operation    : out Mutation_Operation;
      Status            : out Entry_Key_Lookup_Status);

   --  Appends to Into the object key of every copy of Target that is not
   --  gone -- the objects Find_Entry_State finds with Upsert_Operation --
   --  from one listing.  Complete is False, and Into may hold part of the
   --  copies, when that answer cannot be given whole: an invalid target,
   --  one not ready, a listing that could not be read.
   procedure Collect_Live_Objects
     (Target   : Delivery_Target;
      Into     : in out Dasyure_Object_Keys.Key_Vectors.Vector;
      Complete : out Boolean);

   --  How many timeline listings were read since the start, for tests.
   function Listings_Read return Natural;

   --  Resolve the identity of the live status entry materialized for one
   --  canonical object, for producers of counter deltas.  Entry_ID is the
   --  identity the delta must name; Live is False for a tombstone, in which
   --  case no delta should be published.
   procedure Find_Entry_Identity
     (Target    : Delivery_Target;
      Object_ID : String;
      Entry_ID  : out Ada.Strings.Unbounded.Unbounded_String;
      Entry_Key : out Ada.Strings.Unbounded.Unbounded_String;
      Live      : out Boolean;
      Status    : out Entry_Key_Lookup_Status);

   --  The live entries, counted from the names in the timeline.
   procedure Live_Count
     (Target : Delivery_Target;
      Count  : out Natural;
      Status : out Live_Count_Status);

   type Live_Name is record
      Arrival    : Ada.Strings.Unbounded.Unbounded_String;
      Object_MD5 : Ada.Strings.Unbounded.Unbounded_String;
      --  The search field of the name (Dasyure_Maildir_Names).
      Search     : Character := ' ';
   end record;

   type Live_Name_Array is array (Positive range <>) of Live_Name;

   --  The live entries newest first, read from the names alone: when each
   --  arrived and the MD5 of its object.  No copy is opened.  None, and
   --  Complete False, when the timeline could not be read whole.
   function Live_Names
     (Target   : Delivery_Target;
      Complete : out Boolean) return Live_Name_Array;


private
   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   type Delivery_Target is record
      Storage_Root : Text;
      Owner        : Text;
      Timeline     : Timeline_Kind := Federated_Timeline;
      Valid        : Boolean := False;
   end record;

   type Timeline_Mutation is record
      Target_Timeline  : Timeline_Kind := Federated_Timeline;
      Target_Owner     : Text;
      Operation       : Mutation_Operation := Upsert_Operation;
      Entry_Key       : Text;
      Mutation_Key    : Text;
      Entry_ID        : Text;
      Object_ID       : Text;
      Revision        : Text;
      Projection_Type : Projection_Kind := Status_Projection;
      Projection      : Dasyure_JSON.Value := Dasyure_JSON.Create_Null;
      --  A counter delta (Counter_Kind /= No_Counter) carries an empty
      --  projection and no revision: Apply merges Counter_Value into the
      --  membership array of the entry already in the page.
      Counter_Kind    : Counter_Delta_Kind := No_Counter;
      Counter_Value   : Text;
      --  How Apply finds the entry: explicit jobs name every identity and
      --  insertion key; deferred resolutions let the timeline owner find
      --  them, so producers publish without reading the timeline.
      Resolution      : Resolution_Mode := Explicit_Resolution;
      Valid           : Boolean := False;
   end record;

   type Timeline_Cursor is record
      Target_Timeline : Timeline_Kind := Federated_Timeline;
      Target_Owner    : Text;
      Before_Key      : Text;
      Page_Hint       : Text;
      Valid           : Boolean := False;
   end record;

   package Position_Vectors is new Ada.Containers.Vectors
     (Index_Type => Positive, Element_Type => Positive);

   type Timeline_Names is limited record
      Target : Delivery_Target;  --  not valid: nothing was read
      List   : Dasyure_Maildir.Listing;
      Order  : Position_Vectors.Vector;  --  live copies, newest first
   end record;

end Dasyure_Local_Delivery;
