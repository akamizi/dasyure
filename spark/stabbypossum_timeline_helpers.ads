with Stabbypossum_String_Helpers;

package Stabbypossum_Timeline_Helpers
  with SPARK_Mode
is
   pragma Pure;

   function Is_Local_Object_ID
     (ID        : String;
      Actor     : String;
      Actor_Alt : String) return Boolean
     with
       Global => null,
       Post =>
         Is_Local_Object_ID'Result =
           ((Actor'Length > 0
             and then Stabbypossum_String_Helpers.Starts_With (ID, Actor))
            or else
              (Actor_Alt'Length > 0
               and then Stabbypossum_String_Helpers.Starts_With (ID, Actor_Alt)));

   function User_Public_Cache_Required
     (Local_ID        : Boolean;
      Keep_Replied_Me : Boolean;
      Parent_Local    : Boolean) return Boolean
     with
       Global => null,
       Post =>
         User_Public_Cache_Required'Result =
           (Local_ID or else (Keep_Replied_Me and then Parent_Local));

   -- Retaining a known remote parent never grants Federated visibility.
   function Parent_Home_Required
     (Local_ID           : Boolean;
      Keep_Replied_Posts : Boolean;
      Parent_Local       : Boolean;
      Parent_Present     : Boolean) return Boolean
     with
       Global => null,
       Post => Parent_Home_Required'Result =
         (Local_ID and Keep_Replied_Posts
          and not Parent_Local and Parent_Present);
end Stabbypossum_Timeline_Helpers;
