with Ada.Strings.Unbounded;

with Stabbypossum_JSON;

with Stabbypossum_Local_Delivery_Helpers;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_Local_Delivery is
   subtype Timeline_Kind is
     Stabbypossum_Local_Delivery_Helpers.Timeline_Kind;
   subtype Projection_Kind is
     Stabbypossum_Local_Delivery_Helpers.Projection_Kind;
   subtype Mutation_Operation is
     Stabbypossum_Local_Delivery_Helpers.Mutation_Operation;

   Federated_Timeline : constant Timeline_Kind :=
     Stabbypossum_Local_Delivery_Helpers.Federated_Timeline;
   Home_Timeline : constant Timeline_Kind :=
     Stabbypossum_Local_Delivery_Helpers.Home_Timeline;
   Notifications_Timeline : constant Timeline_Kind :=
     Stabbypossum_Local_Delivery_Helpers.Notifications_Timeline;
   Groups_Timeline : constant Timeline_Kind :=
     Stabbypossum_Local_Delivery_Helpers.Groups_Timeline;
   Authored_Timeline : constant Timeline_Kind :=
     Stabbypossum_Local_Delivery_Helpers.Authored_Timeline;

   Status_Projection : constant Projection_Kind :=
     Stabbypossum_Local_Delivery_Helpers.Status_Projection;
   Notification_Projection : constant Projection_Kind :=
     Stabbypossum_Local_Delivery_Helpers.Notification_Projection;

   Upsert_Operation : constant Mutation_Operation :=
     Stabbypossum_Local_Delivery_Helpers.Upsert_Operation;
   Delete_Operation : constant Mutation_Operation :=
     Stabbypossum_Local_Delivery_Helpers.Delete_Operation;

   subtype Counter_Delta_Kind is
     Stabbypossum_Local_Delivery_Helpers.Counter_Delta_Kind;
   No_Counter : constant Counter_Delta_Kind :=
     Stabbypossum_Local_Delivery_Helpers.No_Counter;

   type Delivery_Target is private;
   type Timeline_Mutation is private;
   type Timeline_Cursor is private;
   type Journal_Cursor is private;

   Max_Window_Items : constant Positive :=
     Stabbypossum_Local_Delivery_Helpers.Max_Window_Items;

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

   type Read_Status is
     (Page_Read,
      Page_Not_Found,
      Read_Invalid_Target,
      Read_Invalid_Page_ID,
      Read_Corrupt,
      Read_IO_Error);

   type Validation_Status is
     (Timeline_Valid,
      Timeline_Empty,
      Validation_Invalid_Target,
      Validation_Corrupt,
      Validation_IO_Error,
      Validation_Bound_Exceeded);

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

   type Recovery_Status is
     (Recovery_Ready,
      Recovery_Empty,
      Recovery_Invalid_Target,
      Recovery_Corrupt,
      Recovery_IO_Error,
      Recovery_Bound_Exceeded);

   type Journal_Replay_Status is
     (Journal_Replayed,
      Journal_Empty,
      Journal_Invalid_Target,
      Journal_Invalid_Cursor,
      Journal_Invalid_Limit,
      Journal_Replay_Corrupt,
      Journal_Replay_IO_Error);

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
     (Config : Stabbypossum_Server_Config.Server_Config)
      return Delivery_Target;

   function User_Target
     (User     : Stabbypossum_Storage.User;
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
      Projection      : Stabbypossum_JSON.Value;
      Result          : out Timeline_Mutation;
      Status          : out Decode_Status;
      Counter_Kind    : Counter_Delta_Kind := No_Counter;
      Counter_Value   : String := "");

   --  Decode the closed schema-1 data object carried by kind=local_delivery.
   --  The target's timeline must equal the duplicated timeline binding.
   procedure Decode_Mutation
     (Target : Delivery_Target;
      Data   : Stabbypossum_JSON.Value;
      Result : out Timeline_Mutation;
      Status : out Decode_Status);

   procedure Apply
     (Target   : Delivery_Target;
      Mutation : Timeline_Mutation;
      Status   : out Apply_Status);

   --  Finish at most one already durable target intent. This is also used by
   --  background migration, whose direct Apply has no spool parent to replay.
   procedure Resume_Pending
     (Target : Delivery_Target;
      Status : out Apply_Status);

   procedure Read_Head
     (Target : Delivery_Target;
      Page   : out Stabbypossum_JSON.Value;
      Status : out Read_Status);

   procedure Read_Page
     (Target  : Delivery_Target;
      Page_ID : String;
      Page    : out Stabbypossum_JSON.Value;
      Status  : out Read_Status);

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

   --  Return consumer-ready projections only.  Tombstones and notifications
   --  at or below the durable clear watermark are omitted.  The read is
   --  bounded to the minimum page count for Limit plus one adjacent page.
   procedure Read_Window
     (Target      : Delivery_Target;
      Cursor      : Timeline_Cursor;
      Limit       : Positive;
      Items       : out Stabbypossum_JSON.Value;
      Next_Cursor : out Timeline_Cursor;
      Has_More    : out Boolean;
      ETag        : out Ada.Strings.Unbounded.Unbounded_String;
      Generation  : out Natural;
      Status      : out Window_Status);

   --  Notification clearing advances one durable watermark through the same
   --  per-root mutation gate.  It never rewrites or removes timeline pages.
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

   --  Reapply one bounded chronological window from the immutable durable
   --  mutation journal through the ordinary Apply path.  This is the replay
   --  primitive used to rebuild missing materialized pages; a restart may
   --  safely begin again at First_Journal_Cursor because Apply is idempotent.
   function First_Journal_Cursor
     (Target : Delivery_Target) return Journal_Cursor;

   procedure Replay_Journal
     (Target      : Delivery_Target;
      Cursor      : Journal_Cursor;
      Limit       : Positive;
      Next_Cursor : out Journal_Cursor;
      Has_More    : out Boolean;
      Processed   : out Natural;
      Status      : out Journal_Replay_Status);

   --  Validate the complete immutable journal and reconstruct the disposable
   --  per-target entry-key map.  Startup must call this before publishers or
   --  delete producers are enabled.
   procedure Recover_Journal
     (Target       : Delivery_Target;
      Record_Count : out Natural;
      Status       : out Journal_Recovery_Status);

   --  Every entry the target holds, shown in its pages or not, one Process
   --  call each: its object, its entry key -- when it came into the
   --  timeline -- whether it is live, and its post's created_at, "" when
   --  it has none.  Complete is False when the journal could not be
   --  recovered or a record could not be read.
   procedure Scan_State
     (Target   : Delivery_Target;
      Process  : not null access procedure
        (Object_ID, Entry_Key, Created_At : String; Live : Boolean);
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

   --  Durably reserve one stable, collision-free insertion key before a
   --  local-delivery child is published. Repeating the same target identity
   --  reuses its exact reservation even when the child has not yet reached
   --  Apply. The per-target frontier is advanced durably first: a crash may
   --  leave a harmless gap, but an issued key is never reused for another
   --  identity.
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

   --  O(1) live projection count derived from the durable target journal.
   --  Recover_Journal reconstructs it at startup; publication updates it
   --  idempotently before materialization, so GET never scans page chains.
   procedure Live_Count
     (Target : Delivery_Target;
      Count  : out Natural;
      Status : out Live_Count_Status);

   --  Full, bounded, read-only audit of the chain rooted at head.json.
   --  This procedure never repairs, compacts or republishes a page.
   procedure Validate_Timeline
     (Target      : Delivery_Target;
      Page_Count  : out Natural;
      Entry_Count : out Natural;
      Status      : out Validation_Status);

   --  Startup recovery is serialized with timeline mutation.  It validates
   --  the complete reachable chain and classifies every immediate file in
   --  the root/pages namespaces.  Only recognized .tmp artifacts and an
   --  archive byte-identical to the current head are removed; ambiguous
   --  unreferenced pages fail closed.
   procedure Recover_Timeline
     (Target            : Delivery_Target;
      Page_Count        : out Natural;
      Entry_Count       : out Natural;
      Artifacts_Removed : out Natural;
      Status            : out Recovery_Status);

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
      Projection      : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
      --  A counter delta (Counter_Kind /= No_Counter) carries an empty
      --  projection and no revision: Apply merges Counter_Value into the
      --  membership array of the entry already in the page.
      Counter_Kind    : Counter_Delta_Kind := No_Counter;
      Counter_Value   : Text;
      Valid           : Boolean := False;
   end record;

   type Timeline_Cursor is record
      Target_Timeline : Timeline_Kind := Federated_Timeline;
      Target_Owner    : Text;
      Before_Key      : Text;
      Page_Hint       : Text;
      Valid           : Boolean := False;
   end record;

   type Journal_Cursor is record
      Target_Timeline : Timeline_Kind := Federated_Timeline;
      Target_Owner    : Text;
      After_Record    : Text;
      Valid           : Boolean := False;
   end record;
end Stabbypossum_Local_Delivery;
