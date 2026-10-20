package Stabbypossum_Inbound_Disposition_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Decision_Stage is
     (Global_S2S_Routing,
      User_S2S_Routing,
      Local_C2S_Routing);

   type Inbound_Authority is
     (Canonical_Authority,
      Alias_Authority);

   type Activity_Class is
     (Unknown_Activity,
      Create_Content,
      Update_Content,
      Delete_Content,
      Announce_Content,
      Like_Activity,
      Emoji_React_Activity,
      Block_Activity,
      Protocol_Activity);

   type Audience_Class is
     (Public_Audience,
      Followers_Only_Audience,
      Direct_Audience,
      Unlisted_Audience);

   function Classify_Activity (Name : String) return Activity_Class
     with Global => null;

   type Terminal_Outcome is
     (Rejected,
      Duplicate,
      Dispatch);

   type Decision_Reason is
     (Invalid_Activity,
      Duplicate_Activity,
      Manual_Instance_Nuke,
      Automatic_Instance_Nuke,
      Private_Alias_Activity,
      Unsupported_Alias_Activity,
      Alias_Not_Targeted,
      Public_Alias_Create,
      Public_Alias_Reply,
      Public_Alias_Reblog,
      Public_Alias_Like,
      Alias_Account_Block,
      Opaque_Signal_Quarantined,
      Not_For_Local_User,
      Unsupported_Activity,
      Public_Content,
      Private_Local_Content,
      Protocol_Effect,
      Local_C2S_Content);

   type Activity_Facts is record
      Stage                    : Decision_Stage := Global_S2S_Routing;
      Authority                : Inbound_Authority := Canonical_Authority;
      Activity                 : Activity_Class := Unknown_Activity;
      Structurally_Valid       : Boolean := False;
      Already_Processed        : Boolean := False;
      Audience                 : Audience_Class := Direct_Audience;
      Targets_Local_Alias      : Boolean := False;
      Relevant_To_Local_User   : Boolean := False;
      Explicit_Local_Citation  : Boolean := False;
      Manually_Nuked_Instance  : Boolean := False;
      Automatically_Nuked      : Boolean := False;
      Serious_Activity         : Boolean := False;
      Opaque_Signal_Allowed    : Boolean := True;
      Has_Parent               : Boolean := False;
   end record;

   type Disposition_Plan is record
      Outcome          : Terminal_Outcome := Rejected;
      Reason           : Decision_Reason := Invalid_Activity;
      Fan_Out          : Boolean := False;
      Home_Public      : Boolean := False;
      Home_Private     : Boolean := False;
      Federated        : Boolean := False;
      Notification     : Boolean := False;
      Protocol_State   : Boolean := False;
      Probe_Instance   : Boolean := False;
   end record;

   function Has_Effect (Plan : Disposition_Plan) return Boolean
     with
       Global => null,
       Post =>
         Has_Effect'Result =
           (Plan.Fan_Out
            or else Plan.Home_Public
            or else Plan.Home_Private
            or else Plan.Federated
            or else Plan.Notification
            or else Plan.Protocol_State
            or else Plan.Probe_Instance);

   function Is_Total (Plan : Disposition_Plan) return Boolean
     with
       Global => null,
       Post =>
         Is_Total'Result =
           ((Plan.Outcome = Dispatch and then Has_Effect (Plan))
            or else
              (Plan.Outcome in Rejected | Duplicate
               and then not Has_Effect (Plan)));

   function Decide (Facts : Activity_Facts) return Disposition_Plan
     with
       Global => null,
       Post =>
         Is_Total (Decide'Result)
         and then not
           (Decide'Result.Home_Public and then Decide'Result.Home_Private)
         and then
           (if Decide'Result.Home_Public
            then Facts.Audience in Public_Audience | Unlisted_Audience)
         and then
           (if Decide'Result.Home_Private
            then Facts.Audience in Followers_Only_Audience | Direct_Audience)
         and then
           (if Decide'Result.Notification
            then Facts.Stage = User_S2S_Routing
              and then Facts.Relevant_To_Local_User
              and then Facts.Explicit_Local_Citation)
         and then
           (if (Facts.Authority = Alias_Authority
                or else Facts.Targets_Local_Alias)
              and then Facts.Structurally_Valid
              and then not Facts.Already_Processed
              and then not Facts.Manually_Nuked_Instance
              and then not Facts.Automatically_Nuked
              and then
                ((Facts.Audience /= Public_Audience
                  and then Facts.Activity not in Like_Activity | Block_Activity)
                 or else Facts.Activity not in
                   Create_Content | Announce_Content | Like_Activity
                     | Block_Activity
                 or else
                   (Facts.Authority = Alias_Authority
                    and then not Facts.Targets_Local_Alias))
            then Decide'Result.Outcome = Rejected)
         and then
           (if Facts.Stage = Global_S2S_Routing
              and then Facts.Targets_Local_Alias
              and then Facts.Structurally_Valid
              and then not Facts.Already_Processed
              and then not Facts.Manually_Nuked_Instance
              and then not Facts.Automatically_Nuked
              and then Facts.Audience = Public_Audience
              and then Facts.Activity in
                Create_Content | Announce_Content
              and then Facts.Opaque_Signal_Allowed
            then
              Decide'Result.Outcome = Dispatch
              and then Decide'Result.Federated)
         and then
           (if Facts.Stage = Global_S2S_Routing
              and then Facts.Targets_Local_Alias
              and then Facts.Structurally_Valid
              and then not Facts.Already_Processed
              and then not Facts.Manually_Nuked_Instance
              and then not Facts.Automatically_Nuked
              and then Facts.Activity in Like_Activity | Block_Activity
              and then Facts.Opaque_Signal_Allowed
            then
              Decide'Result.Outcome = Dispatch
              and then Decide'Result.Fan_Out
              and then not Decide'Result.Federated)
         and then
           (if Facts.Stage = Global_S2S_Routing
              and then Facts.Structurally_Valid
              and then not Facts.Already_Processed
              and then not Facts.Manually_Nuked_Instance
              and then not Facts.Automatically_Nuked
              and then
                (Facts.Authority = Canonical_Authority
                 or else Facts.Activity = Create_Content)
              and then Facts.Opaque_Signal_Allowed
              and then Facts.Activity in
                Create_Content | Update_Content | Delete_Content
                  | Announce_Content
              and then Facts.Audience = Public_Audience
              and then
                (if Facts.Targets_Local_Alias
                 then Facts.Activity in
                   Create_Content | Announce_Content | Like_Activity)
              and then
                (if Facts.Authority = Alias_Authority
                 then Facts.Targets_Local_Alias)
            then
              Decide'Result.Outcome = Dispatch
              and then Decide'Result.Federated
              and then Decide'Result.Fan_Out)
         and then
           (if Decide'Result.Federated
            then Facts.Audience = Public_Audience)
         and then
           (if Facts.Audience /= Public_Audience
            then not Decide'Result.Federated);
end Stabbypossum_Inbound_Disposition_Helpers;
