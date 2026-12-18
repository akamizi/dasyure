with Dasyure_Spool_Helpers;

package Dasyure_Local_Delivery_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Schema_Version       : constant Positive := 1;
   Order_Key_Length      : constant Positive := 20;
   Revision_Length       : constant Positive := 64;
   Max_Owner_Bytes       : constant Positive := 128;
   Max_Identity_Bytes    : constant Positive := 8_192;
   Max_Projection_Bytes  : constant Positive := 100_000;
   Max_Page_Bytes        : constant Positive := 2_097_152;
   Max_Items_Per_Page    : constant Positive := 20;
   Max_Window_Items      : constant Positive := 80;
   Max_Window_Pages      : constant Positive := 5;
   Max_Journal_Record_Bytes : constant Positive := 131_072;
   Max_Journal_Replay_Items : constant Positive := 80;

   type Timeline_Kind is
     (Federated_Timeline,
      Home_Timeline,
      Notifications_Timeline,
      Groups_Timeline,
      Authored_Timeline);

   type Projection_Kind is
     (Status_Projection,
      Notification_Projection);

   type Mutation_Operation is (Upsert_Operation, Delete_Operation);

   --  How Apply finds the entry a child names.  Explicit carries both
   --  identities and the insertion key in the job itself (the historical
   --  form).  Existing lets a delete name an entry by identity only and find
   --  its copy, insertion key and mutation frontier inside the timeline
   --  owner; an absent or already deleted entry is skipped.  Object lets a
   --  counter delta find the live status entry materialized for its object by
   --  object identity, then take the entry identity from that copy.
   type Resolution_Mode is
     (Explicit_Resolution,
      Existing_Resolution,
      Object_Resolution);

   type Mutation_Decision is
     (Apply_Mutation,
      Acknowledge_Replay,
      Acknowledge_Stale,
      Reject_Conflict);

   --  The immutable journal binds one logical identity to one insertion key.
   --  A delete can be the first mutation observed for an identity, so a
   --  delayed older upsert may carry the insertion key it chose before that
   --  tombstone was published.  Such an older mutation is stale, not an
   --  identity collision.  Equal/newer mutations with another insertion key
   --  remain conflicts and fail closed.
   type Identity_Binding_Decision is
     (Admit_Identity,
      Acknowledge_Stale_Identity,
      Reject_Identity_Conflict);

   type Capacity_Decision is
     (Item_Fits,
      Rotate_Before_Insert,
      Item_Too_Large);

   type Recovery_File_Kind is
     (Recovery_Head,
      Recovery_Watermark,
      Recovery_Page,
      Recovery_Temporary,
      Recovery_Unknown);

   type Journal_File_Kind is
     (Journal_Record,
      Journal_Temporary,
      Journal_Unknown);

   function Timeline_Name (Timeline : Timeline_Kind) return String
   with
     Global => null,
     Post => Timeline_Name'Result'Length in 4 .. 13;

   function Projection_Name (Kind : Projection_Kind) return String
   with
     Global => null,
     Post => Projection_Name'Result'Length in 6 .. 12;

   function Operation_Name (Operation : Mutation_Operation) return String
   with
     Global => null,
     Post => Operation_Name'Result'Length in 6 .. 7;

   function Resolution_Name (Mode : Resolution_Mode) return String
   with
     Global => null,
     Post =>
       Resolution_Name'Result'Length in 6 .. 8
       and then
         (if Mode = Explicit_Resolution then
             Resolution_Name'Result = "explicit"
          elsif Mode = Existing_Resolution then
             Resolution_Name'Result = "existing"
          else
             Resolution_Name'Result = "object");

   --  Only the two deferred resolutions travel on the wire; the absent field
   --  is Explicit_Resolution.
   function Valid_Resolution_Name (Name : String) return Boolean
   with
     Global => null,
     Post =>
       Valid_Resolution_Name'Result =
         (Name = "existing" or else Name = "object");

   function Resolution_From_Name (Name : String) return Resolution_Mode
   with
     Global => null,
     Post =>
       (if Valid_Resolution_Name (Name) then
          Resolution_Name (Resolution_From_Name'Result) = Name);

   --  A counter delta is an upsert that carries no projection of its own:
   --  it adds or removes one member of one membership array of the entry
   --  already materialized in the page ("who starred", "who reblogged",
   --  "which replies").  The merged projection is computed at Apply time
   --  from the page item, so the result is a deterministic function of the
   --  journal order and a replayed delta is idempotent (set semantics).
   type Counter_Delta_Kind is
     (No_Counter,
      Add_Star,
      Remove_Star,
      Add_Reblog,
      Remove_Reblog,
      Add_Reply,
      Remove_Reply,
      Add_Dislike,
      Remove_Dislike);

   --  Bound on the members of one array; beyond it a delta keeps the entry
   --  unchanged so the projection can never outgrow Max_Projection_Bytes
   --  through counters alone.
   Max_Counter_Members : constant Positive := 4_096;

   function Counter_Name (Kind : Counter_Delta_Kind) return String
   with
     Global => null,
     Post => Counter_Name'Result'Length in 4 .. 14;

   --  No_Counter for an unknown name.  The round-trip with Counter_Name is
   --  checked by the envelope boundary selftest, not proved.
   function Counter_From_Name (Name : String) return Counter_Delta_Kind
   with Global => null;

   function Counter_Adds (Kind : Counter_Delta_Kind) return Boolean
   with
     Global => null,
     Pre => Kind /= No_Counter,
     Post =>
       Counter_Adds'Result =
         (Kind in Add_Star | Add_Reblog | Add_Reply | Add_Dislike);

   --  Name of the projection array the delta edits, and of the integer
   --  count the reader keeps equal to that array's length.
   function Counter_Array_Name (Kind : Counter_Delta_Kind) return String
   with
     Global => null,
     Pre => Kind /= No_Counter,
     Post => Counter_Array_Name'Result'Length in 16 .. 21;

   function Counter_Count_Name (Kind : Counter_Delta_Kind) return String
   with
     Global => null,
     Pre => Kind /= No_Counter,
     Post => Counter_Count_Name'Result'Length in 13 .. 16;

   type Merge_Action is (Insert_Member, Erase_Member, Keep_Members);

   --  Present says whether the delta's value is already a member; Members
   --  is the current array length.
   function Decide_Merge
     (Kind    : Counter_Delta_Kind;
      Present : Boolean;
      Members : Natural) return Merge_Action
   with
     Global => null,
     Pre => Kind /= No_Counter,
     Post =>
       (case Decide_Merge'Result is
          when Insert_Member =>
            Counter_Adds (Kind)
            and then not Present
            and then Members < Max_Counter_Members,
          when Erase_Member =>
            not Counter_Adds (Kind) and then Present,
          when Keep_Members =>
            (if Counter_Adds (Kind)
             then Present or else Members >= Max_Counter_Members
             else not Present));

   function Members_After
     (Members : Natural;
      Action  : Merge_Action) return Natural
   with
     Global => null,
     Pre =>
       Members <= Max_Counter_Members
       and then (if Action = Erase_Member then Members > 0)
       and then (if Action = Insert_Member
                 then Members < Max_Counter_Members),
     Post =>
       Members_After'Result <= Max_Counter_Members
       and then
         (case Action is
            when Insert_Member => Members_After'Result = Members + 1,
            when Erase_Member  => Members_After'Result = Members - 1,
            when Keep_Members  => Members_After'Result = Members);

   function Valid_Order_Key (Value : String) return Boolean
   with
     Global => null,
     Post =>
       Valid_Order_Key'Result =
         (Value'Length = Order_Key_Length
          and then
            (for all Index in Value'First .. Value'First + 15 =>
               Value (Index) in '0' .. '9')
          and then Value (Value'First + 16) = '-'
          and then
            (for all Index in Value'First + 17 .. Value'Last =>
               Value (Index) in '0' .. '9' | 'A' .. 'F'));

   --  Archived page identities are immutable upper bounds. Only the head,
   --  which has no incoming link, may advance its identity as it grows.
   subtype Page_Order_Key is String (1 .. Order_Key_Length);

   function Page_Receives_New_Key
     (Key, Oldest_Key, Next_Page_ID : String) return Boolean
   with
     Global => null,
     Pre => Valid_Order_Key (Key) and then Valid_Order_Key (Oldest_Key)
       and then (Next_Page_ID = "" or else Valid_Order_Key (Next_Page_ID)),
     Post => Page_Receives_New_Key'Result =
       (Key >= Oldest_Key or else Next_Page_ID = "" or else Key > Next_Page_ID);

   function Order_Key_Is_Later (Left, Right : String) return Boolean
   with
     Global => null,
     Pre => Valid_Order_Key (Left) and then Valid_Order_Key (Right),
     Post =>
       Order_Key_Is_Later'Result =
         Dasyure_Spool_Helpers.V2_ID_Is_Later
           (Dasyure_Spool_Helpers.Parse_V2_Queue_ID (Left),
            Dasyure_Spool_Helpers.Parse_V2_Queue_ID (Right));

   function Head_Page_ID
     (Previous_ID, Newest_Key : Page_Order_Key) return Page_Order_Key
   with
     Global => null,
     Pre => Valid_Order_Key (Previous_ID) and then Valid_Order_Key (Newest_Key),
     Post => Valid_Order_Key (Head_Page_ID'Result)
       and then not Order_Key_Is_Later (Previous_ID, Head_Page_ID'Result)
       and then not Order_Key_Is_Later (Newest_Key, Head_Page_ID'Result);

   --  Return the smallest valid mutation frontier greater than Value.  The
   --  empty result is the fail-closed signal at the global key maximum.
   function Successor_Order_Key (Value : String) return String
   with
     Global => null,
     Pre => Valid_Order_Key (Value),
     Post =>
       (if Successor_Order_Key'Result /= "" then
          Valid_Order_Key (Successor_Order_Key'Result)
          and then
            Order_Key_Is_Later (Successor_Order_Key'Result, Value));

   --  Select a collision-free durable reservation frontier. A caller may
   --  retain its suggested chronological key only when no frontier exists or
   --  it is strictly later; otherwise it must consume the exact successor.
   function Select_Reservation_Key
     (Candidate    : String;
      Frontier     : String;
      Has_Frontier : Boolean) return String
   with
     Global => null,
     Pre =>
       Valid_Order_Key (Candidate)
       and then (if Has_Frontier then Valid_Order_Key (Frontier)),
     Post =>
       Select_Reservation_Key'Result =
         (if not Has_Frontier
            or else Order_Key_Is_Later (Candidate, Frontier)
          then Candidate
          else Successor_Order_Key (Frontier));

   function Valid_Revision (Value : String) return Boolean
   with
     Global => null,
     Post =>
       (if Valid_Revision'Result then
          Value'Length = Revision_Length);

   function Valid_Owner
     (Timeline : Timeline_Kind;
      Owner    : String) return Boolean
   with
     Global => null,
     Post =>
       Valid_Owner'Result =
         (if Timeline = Federated_Timeline
          then Owner'Length = 0
          else Owner'Length in 1 .. Max_Owner_Bytes);

   function Timeline_Allows_Projection
     (Timeline   : Timeline_Kind;
      Projection : Projection_Kind) return Boolean
   with
     Global => null,
     Post =>
       Timeline_Allows_Projection'Result =
         (if Timeline = Notifications_Timeline
          then Projection = Notification_Projection
          else Projection = Status_Projection);

   function Mutation_Shape_Valid
     (Operation           : Mutation_Operation;
      Timeline            : Timeline_Kind;
      Projection          : Projection_Kind;
      Entry_Key           : String;
      Mutation_Key        : String;
      Entry_ID_Length     : Natural;
      Object_ID_Length    : Natural;
      Revision            : String;
      Projection_Is_Object : Boolean;
      Projection_Is_Empty : Boolean;
      Projection_Bytes    : Natural;
      Counter_Kind        : Counter_Delta_Kind := No_Counter;
      Counter_Value_Length : Natural := 0;
      Resolution          : Resolution_Mode := Explicit_Resolution) return Boolean
   with
     Global => null,
     Post =>
       (if Mutation_Shape_Valid'Result and then Counter_Kind /= No_Counter
        then Operation = Upsert_Operation
          and then Projection = Status_Projection
          and then (Revision'Length = 0 or else Valid_Revision (Revision))
          and then Projection_Is_Empty
          and then Counter_Value_Length in 1 .. Max_Identity_Bytes
          and then Resolution /= Existing_Resolution)
       and then
         (if Mutation_Shape_Valid'Result
            and then Resolution = Existing_Resolution
          then Operation = Delete_Operation
            and then Counter_Kind = No_Counter)
       and then
         (if Mutation_Shape_Valid'Result
            and then Resolution = Object_Resolution
          then Counter_Kind /= No_Counter);

   function Decide_Mutation
     (Existing            : Boolean;
      Existing_Operation  : Mutation_Operation;
      Existing_Key        : String;
      Existing_Revision   : String;
      Incoming_Operation  : Mutation_Operation;
      Incoming_Key        : String;
      Incoming_Revision   : String) return Mutation_Decision
   with
     Global => null,
     Pre =>
       Valid_Order_Key (Incoming_Key)
       and then (if Incoming_Operation = Upsert_Operation
                 then Valid_Revision (Incoming_Revision)
                 else Incoming_Revision'Length = 0)
       and then
         (if Existing
          then Valid_Order_Key (Existing_Key)
            and then
              (if Existing_Operation = Upsert_Operation
               then Valid_Revision (Existing_Revision)
              else Existing_Revision'Length = 0));

   function Decide_Identity_Binding
     (Existing              : Boolean;
      Existing_Entry_Key    : String;
      Existing_Object_ID    : String;
      Existing_Mutation_Key : String;
      Incoming_Entry_Key    : String;
      Incoming_Object_ID    : String;
      Incoming_Mutation_Key : String) return Identity_Binding_Decision
   with
     Global => null,
     Pre =>
       Valid_Order_Key (Incoming_Entry_Key)
       and then Valid_Order_Key (Incoming_Mutation_Key)
       and then Incoming_Object_ID'Length in 1 .. Max_Identity_Bytes
       and then
         (if Existing
          then Valid_Order_Key (Existing_Entry_Key)
            and then Valid_Order_Key (Existing_Mutation_Key)
            and then Existing_Object_ID'Length in 1 .. Max_Identity_Bytes),
     Post =>
       (if Decide_Identity_Binding'Result = Acknowledge_Stale_Identity
        then Existing
          and then Existing_Object_ID = Incoming_Object_ID
          and then Existing_Entry_Key /= Incoming_Entry_Key
          and then Order_Key_Is_Later
            (Existing_Mutation_Key, Incoming_Mutation_Key))
       and then
         (if Existing
            and then Existing_Object_ID = Incoming_Object_ID
            and then Existing_Entry_Key = Incoming_Entry_Key
          then Decide_Identity_Binding'Result = Admit_Identity);

   function Capacity_For_Insert
     (Item_Count        : Natural;
      Current_Page_Bytes : Natural;
      New_Item_Bytes    : Natural) return Capacity_Decision
   with Global => null;

   function Replacement_Fits
     (Current_Page_Bytes : Natural;
      Old_Item_Bytes     : Natural;
      New_Item_Bytes     : Natural) return Boolean
   with Global => null;

   function Valid_Window_Limit (Limit : Natural) return Boolean
   with
     Global => null,
     Post =>
       Valid_Window_Limit'Result =
         (Limit in 1 .. Max_Window_Items);

   function Valid_Cursor_Shape
     (Timeline        : Timeline_Kind;
      Owner           : String;
      Before_Key      : String;
      Page_Hint       : String) return Boolean
   with
     Global => null,
     Post =>
       (if Valid_Cursor_Shape'Result then
          Valid_Owner (Timeline, Owner)
          and then
            (Before_Key'Length = 0 or else Valid_Order_Key (Before_Key))
          and then
            (Page_Hint'Length = 0 or else Valid_Order_Key (Page_Hint)));

   --  Read at most the minimum pages implied by Limit plus one adjacent page.
   --  This preserves a hard filesystem-I/O bound even when pages contain only
   --  tombstones or entries hidden by the notification watermark.
   function Page_Read_Budget (Limit : Positive) return Positive
   with
     Global => null,
     Pre => Valid_Window_Limit (Limit),
     Post => Page_Read_Budget'Result in 2 .. Max_Window_Pages;

   function Constant_Time_Equal (Left, Right : String) return Boolean
   with
     Global => null,
     Post => Constant_Time_Equal'Result = (Left = Right);

   --  Recovery enumerates only immediate names returned by Dasyure_FS.
   --  This pure classifier is the closed grammar that decides which names
   --  may be interpreted as durable timeline state or proven temporary
   --  publication artifacts.
   function Classify_Recovery_File
     (Name     : String;
      In_Pages : Boolean) return Recovery_File_Kind
   with Global => null;

   --  Journal record names are closed, chronological and target-local:
   --  mutation-<order-key>-<sha256(entry-id)>.json[.tmp].
   function Classify_Journal_File (Name : String) return Journal_File_Kind
   with Global => null;

end Dasyure_Local_Delivery_Helpers;
