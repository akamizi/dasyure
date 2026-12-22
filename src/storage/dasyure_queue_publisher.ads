with Dasyure_JSON;

with Dasyure_Local_Delivery_Helpers;

package Dasyure_Queue_Publisher is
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
      Request         : Dasyure_JSON.Value;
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
      Message         : Dasyure_JSON.Value;
      Request         : Dasyure_JSON.Value;
      Verified_Key_ID : String) return Boolean;
   --  Verified_Key_ID retains the verified owner actor inherited from the
   --  shared-inbox parent.
   --  Parent_Job_ID is the parent's stable logical_id, never its physical
   --  chronological queue_id.

   function Publish_Output
     (Base         : String;
      UID          : String;
      Signer_Actor : String;
      Message      : Dasyure_JSON.Value;
      Inbox        : String;
      P_Status     : Integer := 0;
      No_Retry     : Boolean := False;
      Target_Actor : String := "") return Boolean;

   --  One audience control for one door of one post (doc/audience.md):
   --  the door's thread sends it to that door's servers in turn.  Inbox
   --  is only where the envelope wants an address; Reached lists the
   --  inboxes the social network took the post to.  Its stable id is the
   --  parent's and the door's, so a parent replayed while it is queued
   --  does not queue it again.
   function Publish_Audience
     (Base          : String;
      UID           : String;
      Signer_Actor  : String;
      Message       : Dasyure_JSON.Value;
      Inbox         : String;
      Door          : Natural;
      Reached       : Dasyure_JSON.Value;
      Parent_Job_ID : String) return Boolean
     with Pre => Door <= 3;

   function Publish_User_Message
     (Base    : String;
      UID     : String;
      Message : Dasyure_JSON.Value) return Boolean;

   --  Durable write-ahead publication for a local C2S status Update.  The
   --  private marker is added by this producer, never accepted from HTTP, and
   --  is removed by the worker before local delivery or S2S publication.
   function Publish_Pending_Status_Update
     (Base    : String;
      UID     : String;
      Message : Dasyure_JSON.Value) return Boolean;

   function Publish_Message_Child
     (Base          : String;
      UID           : String;
      Parent_Job_ID : String;
      Message       : Dasyure_JSON.Value) return Boolean;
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

   --  Retention locality: which copies of an expired entry leave a
   --  timeline.  An object is local when its id starts with this server's
   --  Baseurl.
   type Retention_Locality is
     (Retain_All,
      Retain_Local,
      Retain_Remote);

   --  Ask the local worker of a user's notifications timeline to move every
   --  unread copy out of new/.  The request is durable; this returns once it
   --  is queued, not once it has run.
   function Publish_Clear_Notifications
     (Base : String;
      UID  : String) return Boolean;

   --  Ask the local worker of a timeline to scan it for entries older than
   --  Days and publish the deletes that remove them.  One job per timeline;
   --  a request already queued is coalesced.
   function Publish_Local_Retention
     (Base     : String;
      UID      : String;
      Timeline : Dasyure_Local_Delivery_Helpers.Timeline_Kind;
      Days     : Positive;
      Locality : Retention_Locality) return Boolean;

   function Publish_Local_Delivery
     (Base            : String;
      UID             : String;
      Parent_Job_ID   : String;
      Timeline        : Dasyure_Local_Delivery_Helpers.Timeline_Kind;
      Operation       : Dasyure_Local_Delivery_Helpers.Mutation_Operation;
      Entry_Key       : String;
      Mutation_Key    : String;
      Entry_ID        : String;
      Object_ID       : String;
      Revision        : String;
      Projection_Type : Dasyure_Local_Delivery_Helpers.Projection_Kind;
      Projection      : Dasyure_JSON.Value;
      Counter_Kind    : Dasyure_Local_Delivery_Helpers.Counter_Delta_Kind :=
        Dasyure_Local_Delivery_Helpers.No_Counter;
      Counter_Value   : String := "";
      Resolution      : Dasyure_Local_Delivery_Helpers.Resolution_Mode :=
        Dasyure_Local_Delivery_Helpers.Explicit_Resolution) return Boolean;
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
      Message : Dasyure_JSON.Value) return Boolean;

   function Publish_RSS_Hashtag_Poll (Base : String) return Boolean;
   function Publish_Purge (Base : String) return Boolean;
   function Publish_Fsck (Base : String) return Boolean;

   --  A stable host-specific ID coalesces repeated threshold signals while a
   --  durable probe job is already queued.
   function Publish_Instance_Policy_Probe
     (Base        : String;
      Remote_Host : String) return Boolean;

end Dasyure_Queue_Publisher;
