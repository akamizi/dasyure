with Stabbypossum_JSON;

with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

package Stabbypossum_Feeds is
   --  The caller supplies only the authenticated User object. No endpoint in
   --  this API accepts an arbitrary UID, so feed ownership cannot cross an
   --  account boundary.
   function List_JSON
     (User : Stabbypossum_Storage.User) return Stabbypossum_JSON.Value;

   procedure Subscribe
     (Config  : Stabbypossum_Server_Config.Server_Config;
      User    : Stabbypossum_Storage.User;
      URL     : String;
      NSFW    : Boolean;
      Success : out Boolean;
      Error   : out Stabbypossum_Storage.Text);

   procedure Remove
     (User    : Stabbypossum_Storage.User;
      Feed_ID : String;
      Success : out Boolean;
      Error   : out Stabbypossum_Storage.Text);

   procedure Poll_All
     (Config  : Stabbypossum_Server_Config.Server_Config;
      Publish : not null access function
        (User            : Stabbypossum_Storage.User;
         Content         : String;
         Content_Warning : String) return Boolean);
end Stabbypossum_Feeds;
