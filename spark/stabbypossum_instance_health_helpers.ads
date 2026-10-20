package Stabbypossum_Instance_Health_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Nuke_Transition is
     (Reject_Nuke_Target,
      Keep_Nuke_State,
      Create_Manual_Block,
      Remove_Manual_Block);

   function Is_Instance_Admin
     (Authenticated_UID : String;
      Admin_Account     : String) return Boolean
     with
       Global => null,
       Post =>
         Is_Instance_Admin'Result =
           (Authenticated_UID'Length > 0
            and then Admin_Account'Length > 0
            and then Authenticated_UID = Admin_Account);

   function Select_Nuke_Transition
     (Target_Is_HTTP    : Boolean;
      Target_Host       : String;
      Local_Host        : String;
      Requested_Nuked   : Boolean;
      Manually_Blocked  : Boolean;
      Automatically_Blocked : Boolean) return Nuke_Transition
     with
       Global => null,
       Post =>
         Select_Nuke_Transition'Result =
           (if not Target_Is_HTTP
                or else Target_Host'Length = 0
                or else Local_Host'Length = 0
                or else Target_Host = Local_Host
            then Reject_Nuke_Target
            elsif Requested_Nuked and then Automatically_Blocked
            then Create_Manual_Block
            elsif Requested_Nuked = Manually_Blocked
            then Keep_Nuke_State
            elsif Requested_Nuked
            then Create_Manual_Block
            else Remove_Manual_Block);

end Stabbypossum_Instance_Health_Helpers;
