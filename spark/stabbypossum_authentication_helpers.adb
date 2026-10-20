package body Stabbypossum_Authentication_Helpers
  with SPARK_Mode
is
   function Is_Authenticated (UID : String) return Boolean is
   begin
      return UID /= "";
   end Is_Authenticated;

   function Web_UI_Authorized
     (Basic_OK    : Boolean;
      Session_UID : String;
      Target_UID  : String) return Boolean
   is
   begin
      return Basic_OK
        or else
          (Is_Authenticated (Session_UID)
           and then Session_UID = Target_UID);
   end Web_UI_Authorized;
end Stabbypossum_Authentication_Helpers;
