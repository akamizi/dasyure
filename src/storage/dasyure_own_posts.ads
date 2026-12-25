with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

with Dasyure_JSON;
with Dasyure_Server_Config;

--  The posts each user wrote, in user/<uid>/, as the index of a hashtag
--  has its own: the md5 of a post's id on each line, the oldest first.
--
--    own-posts.idx       added to when a post is written
--    own-posts-past.idx  those from before that, found once in the user's
--                        timelines; that it exists says it was done
package Dasyure_Own_Posts is
   use Ada.Strings.Unbounded;

   package ID_Vectors is new Ada.Containers.Vectors
     (Natural, Unbounded_String);

   --  Whether Object is a post of Actor.  A vote in a poll is a Note with
   --  a name, and no post.
   function Is_Own (Actor : String; Object : Dasyure_JSON.Value)
     return Boolean;

   --  True also when it was there already.
   function Add
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      ID     : String) return Boolean;

   function Past_Known
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return Boolean;

   --  Keeps, of IDs, the posts of Actor that are still here.
   function Store_Past
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String;
      Actor  : String;
      IDs    : ID_Vectors.Vector) return Boolean;

   --  The md5 of each post, once, the oldest first.
   function Read
     (Config : Dasyure_Server_Config.Server_Config;
      UID    : String) return ID_Vectors.Vector;

end Dasyure_Own_Posts;
