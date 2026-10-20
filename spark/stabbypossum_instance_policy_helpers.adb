package body Stabbypossum_Instance_Policy_Helpers
  with SPARK_Mode
is
   function Next_Consecutive_Failure_Count
     (Current    : Natural;
      Successful : Boolean) return Natural
   is
   begin
      if Successful then
         return 0;
      elsif Current >= Probe_Failure_Threshold then
         return Probe_Failure_Threshold;
      end if;
      return Current + 1;
   end Next_Consecutive_Failure_Count;

   function Should_Trigger_Probe
     (Consecutive_Failures : Natural;
      Already_Auto_Nuked   : Boolean;
      Already_Opaque       : Boolean;
      Administratively_Passed : Boolean := False) return Boolean
   is
   begin
      return Consecutive_Failures >= Probe_Failure_Threshold
        and then not Already_Auto_Nuked
        and then not Already_Opaque
        and then not Administratively_Passed;
   end Should_Trigger_Probe;

   function Valid_Probe_Host (Host : String) return Boolean is
   begin
      if Host'Length = 0 or else Host'Length > 253
        or else Host (Host'First) = '.'
        or else Host (Host'Last) = '.'
      then
         return False;
      end if;

      for Ch of Host loop
         if not (Ch in 'a' .. 'z'
                 or else Ch in 'A' .. 'Z'
                 or else Ch in '0' .. '9'
                 or else Ch = '.'
                 or else Ch = '-')
         then
            return False;
         end if;
      end loop;
      return True;
   end Valid_Probe_Host;

   function Domain_Covers_Host
     (Policy_Domain : String;
      Local_Host    : String) return Boolean
   is
      Suffix_Start : Integer;
   begin
      if Policy_Domain'Length = 0 or else Local_Host'Length = 0 then
         return False;
      end if;
      if Policy_Domain = Local_Host then
         return True;
      end if;
      if Local_Host'Length <= Policy_Domain'Length then
         return False;
      end if;

      Suffix_Start := Local_Host'Last - Policy_Domain'Length + 1;
      return Suffix_Start > Local_Host'First
        and then Local_Host (Suffix_Start - 1) = '.'
        and then Local_Host (Suffix_Start .. Local_Host'Last) = Policy_Domain;
   end Domain_Covers_Host;

   function Observation_From_Account
     (Found     : Boolean;
      Is_Limited   : Boolean;
      Is_Suspended : Boolean) return Probe_Observation
   is
   begin
      if not Found then
         return Probe_Unknown;
      elsif Is_Suspended then
         return Probe_Suspended;
      elsif Is_Limited then
         return Probe_Limited;
      end if;
      return Probe_Clear;
   end Observation_From_Account;

   function Rank (Observation : Probe_Observation) return Natural is
     (case Observation is
         when Probe_Suspended => 5,
         when Probe_Limited   => 4,
         when Probe_Clear     => 3,
         when Probe_Transient => 2,
         when Probe_Invalid   => 1,
         when Probe_Unknown   => 0);

   function Merge_Account_Observation
     (Current : Probe_Observation;
      Next    : Probe_Observation) return Probe_Observation
   is
   begin
      return (if Rank (Next) > Rank (Current) then Next else Current);
   end Merge_Account_Observation;

   function Decide (Report : Probe_Report) return Policy_Decision is
   begin
      if Report.Domain_Blocks in Probe_Limited | Probe_Suspended
        or else Report.Account_Lookup in Probe_Limited | Probe_Suspended
        or else Report.Account_Search in Probe_Limited | Probe_Suspended
      then
         return Policy_Automatic_Nuke;
      elsif Report.Domain_Blocks = Probe_Clear
        or else Report.Account_Lookup = Probe_Clear
        or else Report.Account_Search = Probe_Clear
      then
         return Policy_Green;
      end if;
      return Policy_Opaque;
   end Decide;

   function Select_Automatic_State_Action
     (Decision           : Policy_Decision;
      Already_Auto_Nuked : Boolean;
      Already_Opaque     : Boolean) return Automatic_State_Action
   is
   begin
      case Decision is
         when Policy_Automatic_Nuke =>
            return
              (if Already_Auto_Nuked
               then Keep_Automatic_State
               else Create_Automatic_Nuke);
         when Policy_Green =>
            --  An automatic block is lifted only when the public probes
            --  answer and answer clear: the instance is reachable, and
            --  it is no longer blocking or silencing us.  Nothing else
            --  lifts it.
            if Already_Auto_Nuked then
               return Remove_Automatic_Nuke;
            elsif Already_Opaque then
               return Remove_Opaque_Instance;
            end if;
            return Keep_Automatic_State;
         when Policy_Opaque =>
            if Already_Auto_Nuked then
               return Replace_Automatic_Nuke_With_Opaque;
            elsif Already_Opaque then
               return Keep_Automatic_State;
            end if;
            return Record_Opaque_Instance;
      end case;
   end Select_Automatic_State_Action;

   function Select_Inbound_State_Action
     (Signature_Verified : Boolean;
      Serious_Activity   : Boolean;
      Already_Auto_Nuked : Boolean;
      Already_Opaque     : Boolean) return Inbound_State_Action
   is
   begin
      if not Signature_Verified or else not Serious_Activity then
         return Ignore_Inbound_Proof;
      elsif Already_Auto_Nuked then
         --  Nothing to record: the door is shut and the sweep decides.
         return Ignore_Inbound_Proof;
      elsif Already_Opaque then
         return Keep_Opaque_Instance;
      end if;
      return Ignore_Inbound_Proof;
   end Select_Inbound_State_Action;

   function Is_Poll_Vote_Shape
     (Activity_Type : String;
      Object_Type : String;
      Has_Choice : Boolean;
      Parent_Is_Question : Boolean) return Boolean
   is
   begin
      return Activity_Type = "Create"
        and then Object_Type in "Note" | "Article"
        and then Has_Choice and then Parent_Is_Question;
   end Is_Poll_Vote_Shape;

   function Classify_Opaque_Signal
     (Activity_Type               : String;
      Object_Type                 : String;
      Is_Poll_Vote                : Boolean;
      Is_Validated_Group_Transport : Boolean) return Opaque_Signal_Kind
   is
   begin
      if Activity_Type = "Announce" and then Is_Validated_Group_Transport then
         return Followed_Group_Transport;
      elsif Is_Poll_Vote then
         return Poll_Vote_Signal;
      elsif (Activity_Type = "Undo"
             and then Object_Type in "Follow" | "Like" | "EmojiReact"
                                      | "Announce")
        or else (Activity_Type = "Reject" and then Object_Type = "Follow")
      then
         return Withdrawal_Signal;
      elsif Activity_Type = "Follow"
        or else (Activity_Type = "Accept" and then Object_Type = "Follow")
      then
         return Follow_Signal;
      elsif Activity_Type = "Like" then
         return Like_Signal;
      elsif Activity_Type = "EmojiReact" then
         return Emoji_Reaction_Signal;
      elsif Activity_Type = "Announce" then
         return Reblog_Signal;
      elsif Activity_Type = "Flag" then
         return Report_Signal;
      end if;
      return Ordinary_Content;
   end Classify_Opaque_Signal;

   function Select_Opaque_Activity_Action
     (Instance_Is_Opaque : Boolean;
      Direction          : Federation_Direction;
      Signal             : Opaque_Signal_Kind) return Opaque_Activity_Action
   is
   begin
      if not Instance_Is_Opaque
        or else Direction = Inbound_S2S
        or else Signal in Ordinary_Content
                          | Withdrawal_Signal
                          | Followed_Group_Transport
      then
         return Allow_Activity;
      elsif Signal = Report_Signal and then Direction = Outbound_C2S then
         return Keep_Report_Local;
      elsif Direction = Outbound_C2S then
         return Reject_Client_Action;
      end if;
      return Discard_Before_Delivery;
   end Select_Opaque_Activity_Action;
end Stabbypossum_Instance_Policy_Helpers;
