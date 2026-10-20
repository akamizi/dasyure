package body Stabbypossum_Instance_Health_Helpers
  with SPARK_Mode
is
   function Is_Instance_Admin
     (Authenticated_UID : String;
      Admin_Account     : String) return Boolean
   is
   begin
      return Authenticated_UID'Length > 0
        and then Admin_Account'Length > 0
        and then Authenticated_UID = Admin_Account;
   end Is_Instance_Admin;

   function Select_Nuke_Transition
     (Target_Is_HTTP    : Boolean;
      Target_Host       : String;
      Local_Host        : String;
      Requested_Nuked   : Boolean;
      Manually_Blocked  : Boolean;
      Automatically_Blocked : Boolean) return Nuke_Transition
   is
   begin
      if not Target_Is_HTTP
        or else Target_Host'Length = 0
        or else Local_Host'Length = 0
        or else Target_Host = Local_Host
      then
         return Reject_Nuke_Target;
      elsif Requested_Nuked and then Automatically_Blocked then
         return Create_Manual_Block;
      elsif Requested_Nuked = Manually_Blocked then
         return Keep_Nuke_State;
      elsif Requested_Nuked then
         return Create_Manual_Block;
      else
         return Remove_Manual_Block;
      end if;
   end Select_Nuke_Transition;

end Stabbypossum_Instance_Health_Helpers;
