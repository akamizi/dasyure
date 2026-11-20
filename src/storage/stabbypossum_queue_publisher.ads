with Stabbypossum_JSON;

with Stabbypossum_Local_Delivery_Helpers;

package Stabbypossum_Queue_Publisher is
   --  The only producer-facing boundary for the durable spool.  These
   --  operations construct the control data kept inside the typed envelope;
   --  physical paths and lifecycle state remain private to the spool.

   type Verified_Input_Status is
     (Input_Published,
      Input_Already_Present,
      Input_Previously_Quarantined,
      Input_Invalid,
      Input_Too_Large,
      Input_Source_Full,
      Input_Global_Full,
      Input_IO_Failure,
      Input_Ambiguous_IO,
      Input_Try_Again,
      Input_Spool_Starting);

   procedure Publish_Verified_Input
     (Base            : String;
      UID             : String;
      Raw_Body        : String;
      Request         : Stabbypossum_JSON.Value;
      Verified_Key_ID : String;
      Activity_ID     : String;
      Status          : out Verified_Input_Status;
      Hold_Seconds    : Natural := 0);
   --  Verified_Key_ID is the verified public-key owner actor, not the raw
   --  publicKey.id URI (which may include a #main-key fragment).
   --
   --  Hold_Seconds is the tarpit: the activity is admitted exactly as it
   --  would have been, and its due date is put that far out, so it waits
   --  in the spool instead of being worked now.  Zero is the ordinary
   --  case and means immediately.  Nothing is refused for standing any
   --  more -- the penalty is always time.

   --  Idempotent fanout from one durable shared-inbox parent.  Replaying the
   --  parent after a crash resolves to the same child control file per UID.
   function Publish_Input_Child
     (Base            : String;
      UID             : String;
      Parent_Job_ID   : String;
      Message         : Stabbypossum_JSON.Value;
      Request         : Stabbypossum_JSON.Value;
      Verified_Key_ID : String) return Boolean;
   --  Verified_Key_ID retains the verified owner actor inherited from the
   --  shared-inbox parent.
   --  Parent_Job_ID is the parent's stable logical_id, never its physical
   --  chronological queue_id.

   function Publish_Output
     (Base         : String;
      UID          : String;
      Signer_Actor : String;
      Message      : Stabbypossum_JSON.Value;
      Inbox        : String;
      P_Status     : Integer := 0;
      No_Retry     : Boolean := False;
      Target_Actor : String := "";
      Broadcast    : Boolean := False) return Boolean;

   function Publish_User_Message
     (Base    : String;
      UID     : String;
      Message : Stabbypossum_JSON.Value) return Boolean;

   --  Durable write-ahead publication for a local C2S status Update.  The
   --  private marker is added by this producer, never accepted from HTTP, and
   --  is removed by the worker before local delivery or S2S publication.
   function Publish_Pending_Status_Update
     (Base    : String;
      UID     : String;
      Message : Stabbypossum_JSON.Value) return Boolean;

   function Publish_Message_Child
     (Base          : String;
      UID           : String;
      Parent_Job_ID : String;
      Message       : Stabbypossum_JSON.Value) return Boolean;
   --  Parent_Job_ID is the parent's stable logical_id, never its physical
   --  chronological queue_id.

   function Publish_Scheduled
     (Base        : String;
      UID         : String;
      Object_ID   : String;
      Published   : String) return Boolean;

   --  One line of an uploaded account list.  The same account twice in
   --  one batch is one job.
   function Publish_Account_Import
     (Base      : String;
      UID       : String;
      Operation : String;
      Account   : String;
      Batch     : String) return Boolean;

   function Publish_Local_Delivery
     (Base            : String;
      UID             : String;
      Parent_Job_ID   : String;
      Timeline        : Stabbypossum_Local_Delivery_Helpers.Timeline_Kind;
      Operation       : Stabbypossum_Local_Delivery_Helpers.Mutation_Operation;
      Entry_Key       : String;
      Mutation_Key    : String;
      Entry_ID        : String;
      Object_ID       : String;
      Revision        : String;
      Projection_Type : Stabbypossum_Local_Delivery_Helpers.Projection_Kind;
      Projection      : Stabbypossum_JSON.Value;
      Counter_Kind    : Stabbypossum_Local_Delivery_Helpers.Counter_Delta_Kind :=
        Stabbypossum_Local_Delivery_Helpers.No_Counter;
      Counter_Value   : String := "") return Boolean;
   --  Publishes one idempotent semantic child. Parent_Job_ID is the parent's
   --  stable logical_id and is part of the child logical identity; a physical
   --  queue_id must never be supplied here. The target timeline and owner
   --  select the maildrop. The caller supplies no filesystem path.

   function Publish_Actor_Refresh
     (Base            : String;
      UID             : String;
      Actor           : String;
      Forward_Seconds : Natural := 0) return Boolean;

   function Publish_Object_Request
     (Base            : String;
      UID             : String;
      Object_ID       : String;
      Forward_Seconds : Natural := 0;
      Deliver_Home    : Boolean := False) return Boolean;

   function Publish_Verify_Links
     (Base : String;
      UID  : String) return Boolean;

   function Publish_Notify_Webhook
     (Base    : String;
      UID     : String;
      Message : Stabbypossum_JSON.Value;
      Event_ID : String := "") return Boolean;

   function Publish_Collect_Outbox
     (Base  : String;
      UID   : String;
      Actor : String) return Boolean;

   function Publish_Collect_Replies
     (Base      : String;
      UID       : String;
      Object_ID : String) return Boolean;

   function Publish_Close_Question
     (Base            : String;
      UID             : String;
      Object_ID       : String;
      Forward_Seconds : Natural := 0) return Boolean;

   function Publish_Webmention
     (Base    : String;
      Message : Stabbypossum_JSON.Value) return Boolean;

   function Publish_RSS_Hashtag_Poll (Base : String) return Boolean;
   function Publish_Purge (Base : String) return Boolean;
   function Publish_Fsck (Base : String) return Boolean;

   function Publish_Email
     (Base    : String;
      Message : Stabbypossum_JSON.Value;
      Event_ID : String := "") return Boolean;

   --  A stable host-specific ID coalesces repeated threshold signals while a
   --  durable probe job is already queued.
   function Publish_Instance_Policy_Probe
     (Base        : String;
      Remote_Host : String) return Boolean;

   function Publish_Ntfy
     (Base    : String;
      UID     : String;
      Message : String;
      Event_ID : String := "") return Boolean;

end Stabbypossum_Queue_Publisher;
