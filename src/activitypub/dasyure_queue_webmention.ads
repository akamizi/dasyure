with Dasyure_Storage;

package Dasyure_Queue_Webmention is
   --  Verify the rel=me links declared in a user's profile metadata.
   function Verify_Links
     (User : Dasyure_Storage.User) return Boolean;

   --  Discover and send Webmentions for the links in an ActivityPub object.
   procedure Process (Source, Content : String);
end Dasyure_Queue_Webmention;
