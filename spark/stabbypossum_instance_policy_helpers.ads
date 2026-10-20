package Stabbypossum_Instance_Policy_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Probe_Failure_Threshold : constant Positive := 10;

   --  Each probe reports only what it can prove. Unknown, transient and
   --  malformed responses remain distinct for diagnostics, but none of them
   --  is evidence that a remote instance is open.
   type Probe_Observation is
     (Probe_Unknown,
      Probe_Clear,
      Probe_Limited,
      Probe_Suspended,
      Probe_Transient,
      Probe_Invalid);

   type Probe_Report is record
      Domain_Blocks  : Probe_Observation := Probe_Unknown;
      Account_Lookup : Probe_Observation := Probe_Unknown;
      Account_Search : Probe_Observation := Probe_Unknown;
   end record;

   type Policy_Decision is
     (Policy_Green,
      Policy_Automatic_Nuke,
      Policy_Opaque);

   type Automatic_State_Action is
     (Keep_Automatic_State,
      Create_Automatic_Nuke,
      Record_Opaque_Instance,
      Replace_Automatic_Nuke_With_Opaque,
      Remove_Opaque_Instance,
      Remove_Automatic_Nuke);

   --  What arriving traffic may still change about an instance's
   --  standing, which is now very little.  Traffic used to be read as
   --  proof that an automatic block could be lifted; it was not proof
   --  of anything.  An instance that only silenced us kept receiving
   --  our followers' messages, so their arrival said nothing about
   --  whether we were still shut out -- and a blocked instance is
   --  refused at the door now, so nothing of its arrives to be read.
   --  Readmission is the daily sweep's business: probes answered, and
   --  answered clear.
   type Inbound_State_Action is
     (Ignore_Inbound_Proof,
      Keep_Opaque_Instance);

   type Federation_Direction is
     (Inbound_S2S,
      Outbound_C2S,
      Outbound_S2S);

   type Opaque_Signal_Kind is
     (Ordinary_Content,
      Follow_Signal,
      Like_Signal,
      Emoji_Reaction_Signal,
      Reblog_Signal,
      Report_Signal,
      Poll_Vote_Signal,
      Withdrawal_Signal,
      Followed_Group_Transport);

   type Opaque_Activity_Action is
     (Allow_Activity,
      Reject_Inbound_Activity,
      Reject_Client_Action,
      Discard_Before_Delivery,
      Keep_Report_Local);

   function Next_Consecutive_Failure_Count
     (Current    : Natural;
      Successful : Boolean) return Natural
     with
       Global => null,
       Post =>
         Next_Consecutive_Failure_Count'Result =
           (if Successful then 0
            elsif Current >= Probe_Failure_Threshold
            then Probe_Failure_Threshold
            else Current + 1);

   function Should_Trigger_Probe
     (Consecutive_Failures : Natural;
      Already_Auto_Nuked   : Boolean;
      Already_Opaque       : Boolean;
      Administratively_Passed : Boolean := False) return Boolean
     with
       Global => null,
       Post =>
         Should_Trigger_Probe'Result =
           (Consecutive_Failures >= Probe_Failure_Threshold
            and then not Already_Auto_Nuked
            and then not Already_Opaque
            and then not Administratively_Passed);

   function Valid_Probe_Host (Host : String) return Boolean
     with Global => null;

   function Domain_Covers_Host
     (Policy_Domain : String;
      Local_Host    : String) return Boolean
     with Global => null;

   function Observation_From_Account
     (Found     : Boolean;
      Is_Limited   : Boolean;
      Is_Suspended : Boolean) return Probe_Observation
     with
       Global => null,
       Post =>
         Observation_From_Account'Result =
           (if not Found then Probe_Unknown
            elsif Is_Suspended then Probe_Suspended
            elsif Is_Limited then Probe_Limited
            else Probe_Clear);

   --  A restriction on any canonical or alias identity wins. Otherwise one
   --  exact clear identity is sufficient to make this probe conclusive.
   function Merge_Account_Observation
     (Current : Probe_Observation;
      Next    : Probe_Observation) return Probe_Observation
     with Global => null;

   function Decide (Report : Probe_Report) return Policy_Decision
     with
       Global => null,
       Post =>
         (if Report.Domain_Blocks in Probe_Limited | Probe_Suspended
              or else
            Report.Account_Lookup in Probe_Limited | Probe_Suspended
              or else
            Report.Account_Search in Probe_Limited | Probe_Suspended
          then Decide'Result = Policy_Automatic_Nuke
          elsif Report.Domain_Blocks = Probe_Clear
              or else Report.Account_Lookup = Probe_Clear
              or else Report.Account_Search = Probe_Clear
          then Decide'Result = Policy_Green
          else Decide'Result = Policy_Opaque);

   function Select_Automatic_State_Action
     (Decision           : Policy_Decision;
      Already_Auto_Nuked : Boolean;
      Already_Opaque     : Boolean) return Automatic_State_Action
     with Global => null;

   function Select_Inbound_State_Action
     (Signature_Verified : Boolean;
      Serious_Activity   : Boolean;
      Already_Auto_Nuked : Boolean;
      Already_Opaque     : Boolean) return Inbound_State_Action
     with
       Global => null,
       Post =>
         Select_Inbound_State_Action'Result =
           (if not Signature_Verified or else not Serious_Activity
            then Ignore_Inbound_Proof
            elsif Already_Auto_Nuked
            then Ignore_Inbound_Proof
            elsif Already_Opaque
            then Keep_Opaque_Instance
            else Ignore_Inbound_Proof);

   --  Match the vote effect's shape, independent of rendered content. Peers
   --  may render an empty source as <br>, or attach text to a named choice.
   function Is_Poll_Vote_Shape
     (Activity_Type : String;
      Object_Type : String;
      Has_Choice : Boolean;
      Parent_Is_Question : Boolean) return Boolean
     with Global => null,
       Post => Is_Poll_Vote_Shape'Result =
         (Activity_Type = "Create" and then Object_Type in "Note" | "Article"
          and then Has_Choice and then Parent_Is_Question);

   function Classify_Opaque_Signal
     (Activity_Type               : String;
      Object_Type                 : String;
      Is_Poll_Vote                : Boolean;
      Is_Validated_Group_Transport : Boolean) return Opaque_Signal_Kind
     with Global => null;

   --  Nothing arriving is refused for the standing of the instance that
   --  sent it.  What an opaque instance sends is held at reception and
   --  worked when its due date comes, so by the time this is asked the
   --  penalty has already been paid in the only currency there is --
   --  time.  Refusing here as well would charge twice, and would tell
   --  the sender precisely what happened, which a delay never does.
   --
   --  The outbound answers are not penalties and stay: they are what we
   --  do, not what we exact.  We do not hand a report to an instance we
   --  cannot observe, and we do not spend deliveries on one that may
   --  have blocked us without being able to say so.
   function Select_Opaque_Activity_Action
     (Instance_Is_Opaque : Boolean;
      Direction          : Federation_Direction;
      Signal             : Opaque_Signal_Kind) return Opaque_Activity_Action
     with
       Global => null,
       Post =>
         (if not Instance_Is_Opaque
              or else Direction = Inbound_S2S
              or else Signal in Ordinary_Content
                                | Withdrawal_Signal
                                | Followed_Group_Transport
          then Select_Opaque_Activity_Action'Result = Allow_Activity
          elsif Signal = Report_Signal and then Direction = Outbound_C2S
          then Select_Opaque_Activity_Action'Result = Keep_Report_Local
          elsif Direction = Outbound_C2S
          then Select_Opaque_Activity_Action'Result = Reject_Client_Action
          else Select_Opaque_Activity_Action'Result =
                 Discard_Before_Delivery);
end Stabbypossum_Instance_Policy_Helpers;
