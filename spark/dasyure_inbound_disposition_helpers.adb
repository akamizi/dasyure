package body Dasyure_Inbound_Disposition_Helpers
  with SPARK_Mode
is
   function Classify_Activity (Name : String) return Activity_Class is
   begin
      if Name = "Create" then
         return Create_Content;
      elsif Name = "Update" then
         return Update_Content;
      elsif Name = "Delete" then
         return Delete_Content;
      elsif Name = "Announce" then
         return Announce_Content;
      elsif Name = "Like" or else Name = "Dislike" then
         --  A Dislike travels the same road as a Like: it reaches the
         --  object, moves a counter, and notifies nobody.  Which of the two
         --  it is stays in the activity type, where the handler reads it.
         return Like_Activity;
      elsif Name = "EmojiReact" then
         return Emoji_React_Activity;
      elsif Name = "Block" then
         return Block_Activity;
      elsif Name in "Accept" | "Reject" | "Flag" | "Follow" | "Move"
        | "Ping" | "Pong" | "QuoteRequest" | "Undo"
      then
         return Protocol_Activity;
      end if;
      return Unknown_Activity;
   end Classify_Activity;

   function Empty_Plan
     (Outcome : Terminal_Outcome;
      Reason  : Decision_Reason) return Disposition_Plan
   is
   begin
      return
        (Outcome        => Outcome,
         Reason         => Reason,
         Fan_Out        => False,
         Home_Public    => False,
         Home_Private   => False,
         Federated      => False,
         Notification   => False,
         Protocol_State => False,
         Probe_Instance => False);
   end Empty_Plan;

   function Has_Effect (Plan : Disposition_Plan) return Boolean is
   begin
      return Plan.Fan_Out
        or else Plan.Home_Public
        or else Plan.Home_Private
        or else Plan.Federated
        or else Plan.Notification
        or else Plan.Protocol_State
        or else Plan.Probe_Instance;
   end Has_Effect;

   function Is_Total (Plan : Disposition_Plan) return Boolean is
   begin
      return
        (Plan.Outcome = Dispatch and then Has_Effect (Plan))
        or else
          (Plan.Outcome in Rejected | Duplicate
           and then not Has_Effect (Plan));
   end Is_Total;

   function Decide (Facts : Activity_Facts) return Disposition_Plan is
      Plan : Disposition_Plan;
   begin
      if not Facts.Structurally_Valid then
         return Empty_Plan (Rejected, Invalid_Activity);
      elsif Facts.Already_Processed then
         return Empty_Plan (Duplicate, Duplicate_Activity);
      elsif Facts.Manually_Nuked_Instance then
         return Empty_Plan (Rejected, Manual_Instance_Nuke);
      elsif Facts.Automatically_Nuked then
         --  The signed-activity proof that may lift the automatic nuke runs
         --  before this plan is enforced; until the probe clears the
         --  instance, nothing it sends reaches a timeline.
         return Empty_Plan (Rejected, Automatic_Instance_Nuke);
      elsif (Facts.Authority = Alias_Authority
             or else Facts.Targets_Local_Alias)
        and then Facts.Audience /= Public_Audience
        and then Facts.Activity not in Like_Activity | Block_Activity
      then
         return Empty_Plan (Rejected, Private_Alias_Activity);
      elsif (Facts.Authority = Alias_Authority
             or else Facts.Targets_Local_Alias)
        and then Facts.Activity not in
          Create_Content | Announce_Content | Like_Activity | Block_Activity
      then
         return Empty_Plan (Rejected, Unsupported_Alias_Activity);
      elsif Facts.Authority = Alias_Authority
        and then not Facts.Targets_Local_Alias
      then
         return Empty_Plan (Rejected, Alias_Not_Targeted);
      elsif not Facts.Opaque_Signal_Allowed
        and then Facts.Stage /= Global_S2S_Routing
      then
         return Empty_Plan (Rejected, Opaque_Signal_Quarantined);
      elsif Facts.Activity = Unknown_Activity then
         return Empty_Plan (Rejected, Unsupported_Activity);
      end if;

      Plan := Empty_Plan (Dispatch, Protocol_Effect);

      case Facts.Stage is
         when Global_S2S_Routing =>
            Plan.Fan_Out := True;
            Plan.Protocol_State :=
              Facts.Authority = Canonical_Authority
              and then Facts.Activity = Delete_Content;
            if Facts.Opaque_Signal_Allowed
              and then Facts.Activity in
                Create_Content | Update_Content | Delete_Content
                  | Announce_Content
              and then Facts.Audience = Public_Audience
            then
               Plan.Federated := True;
               Plan.Reason :=
                 (if Facts.Targets_Local_Alias
                  then
                    (if Facts.Activity = Announce_Content
                     then Public_Alias_Reblog
                     elsif Facts.Activity = Create_Content
                       and then Facts.Has_Parent
                     then Public_Alias_Reply
                     else Public_Alias_Create)
                  else Public_Content);
            elsif Facts.Targets_Local_Alias
              and then Facts.Activity = Like_Activity
            then
               Plan.Reason := Public_Alias_Like;
            elsif Facts.Targets_Local_Alias
              and then Facts.Activity = Block_Activity
            then
               Plan.Reason := Alias_Account_Block;
            else
               Plan.Reason := Protocol_Effect;
            end if;

         when User_S2S_Routing =>
            if not Facts.Relevant_To_Local_User then
               return Empty_Plan (Rejected, Not_For_Local_User);
            end if;

            if Facts.Activity in Create_Content | Update_Content then
               if Facts.Audience in Public_Audience | Unlisted_Audience then
                  Plan.Home_Public := True;
                  Plan.Reason := Public_Content;
               else
                  Plan.Home_Private := True;
                  Plan.Reason := Private_Local_Content;
               end if;
               Plan.Notification := Facts.Explicit_Local_Citation;
            elsif Facts.Activity = Announce_Content then
               Plan.Protocol_State := True;
               if Facts.Audience in Public_Audience | Unlisted_Audience then
                  Plan.Home_Public := True;
               else
                  Plan.Home_Private := True;
               end if;
               Plan.Notification := Facts.Explicit_Local_Citation;
               Plan.Reason := Protocol_Effect;
            else
               Plan.Protocol_State := True;
               Plan.Notification := Facts.Explicit_Local_Citation;
               Plan.Reason := Protocol_Effect;
            end if;

         when Local_C2S_Routing =>
            if Facts.Activity not in Create_Content | Update_Content
            then
               Plan.Protocol_State := True;
               Plan.Reason := Protocol_Effect;
            else
               if Facts.Audience in Public_Audience | Unlisted_Audience then
                  Plan.Home_Public := True;
                  Plan.Federated := Facts.Audience = Public_Audience;
               else
                  Plan.Home_Private := True;
               end if;
               Plan.Reason := Local_C2S_Content;
            end if;
      end case;

      return Plan;
   end Decide;
end Dasyure_Inbound_Disposition_Helpers;
