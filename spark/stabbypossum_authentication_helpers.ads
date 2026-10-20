package Stabbypossum_Authentication_Helpers
  with SPARK_Mode
is
   pragma Pure;

   function Is_Authenticated (UID : String) return Boolean
     with
       Global => null,
       Post => Is_Authenticated'Result = (UID /= "");

   function Web_UI_Authorized
     (Basic_OK    : Boolean;
      Session_UID : String;
      Target_UID  : String) return Boolean
     with
       Global => null,
       Post =>
         Web_UI_Authorized'Result =
           (Basic_OK
            or else
              (Is_Authenticated (Session_UID)
               and then Session_UID = Target_UID));
end Stabbypossum_Authentication_Helpers;
