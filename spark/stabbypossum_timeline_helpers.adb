package body Stabbypossum_Timeline_Helpers
  with SPARK_Mode
is
   function Is_Local_Object_ID
     (ID        : String;
      Actor     : String;
      Actor_Alt : String) return Boolean
   is
   begin
      return
        (Actor'Length > 0
         and then Stabbypossum_String_Helpers.Starts_With (ID, Actor))
        or else
          (Actor_Alt'Length > 0
           and then Stabbypossum_String_Helpers.Starts_With (ID, Actor_Alt));
   end Is_Local_Object_ID;

   function User_Public_Cache_Required
     (Local_ID        : Boolean;
      Keep_Replied_Me : Boolean;
      Parent_Local    : Boolean) return Boolean
   is
   begin
      return Local_ID or else (Keep_Replied_Me and then Parent_Local);
   end User_Public_Cache_Required;

   function Parent_Home_Required
     (Local_ID           : Boolean;
      Keep_Replied_Posts : Boolean;
      Parent_Local       : Boolean;
      Parent_Present     : Boolean) return Boolean
   is
   begin
      return Local_ID and Keep_Replied_Posts
        and not Parent_Local and Parent_Present;
   end Parent_Home_Required;
end Stabbypossum_Timeline_Helpers;
