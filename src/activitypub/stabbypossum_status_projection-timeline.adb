with Ada.Strings.Unbounded;

with Stabbypossum_Counter_Delivery;
with Stabbypossum_Group_Port;
with Stabbypossum_Groups.Federation;
with Stabbypossum_Log;
with Stabbypossum_Queue_Common;
with Stabbypossum_S2S_HTTP;

package body Stabbypossum_Status_Projection.Timeline is
   use type Stabbypossum_JSON.Value_Kind;

   --  For the web UI only: "via @group@host, ..." beside the author, the
   --  communities the reader follows that the post is in; clients ignore
   --  the field.  A post that is neither public nor unlisted is in one
   --  only when it relayed the post.
   function With_Communities
     (Config     : Stabbypossum_Server_Config.Server_Config;
      Reader     : Stabbypossum_Storage.User;
      Projection : Stabbypossum_JSON.Value;
      Object     : Stabbypossum_JSON.Value;
      Announcer  : String) return Stabbypossum_JSON.Value
   is
      Communities : constant Stabbypossum_JSON.Value :=
        Stabbypossum_Groups.Federation.Communities_Of
          (Stabbypossum_Group_Port.For_Reader (Config, Reader),
           Object, Announcer,
           Only_Relayed =>
             Stabbypossum_Queue_Common.String_Field (Projection, "visibility")
               not in "public" | "unlisted");
      Handles : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Array;
      Result  : Stabbypossum_JSON.Value := Projection;
   begin
      if Stabbypossum_JSON.Kind (Projection) /= Stabbypossum_JSON.Object_Value
        or else Stabbypossum_JSON.Length (Communities) = 0
      then
         return Projection;
      end if;
      for Index in 1 .. Stabbypossum_JSON.Length (Communities) loop
         Stabbypossum_JSON.Append
           (Handles,
            Stabbypossum_JSON.Create
              (Stabbypossum_Counter_Delivery.Handle_Of
                 (Config,
                  Stabbypossum_JSON.As_String
                    (Stabbypossum_JSON.Element (Communities, Index)))));
      end loop;
      Stabbypossum_JSON.Set_Field (Result, "instance_community", Handles);
      return Result;
   end With_Communities;

   function For_Timeline
     (Config    : Stabbypossum_Server_Config.Server_Config;
      Reader    : Stabbypossum_Storage.User;
      Object    : Stabbypossum_JSON.Value;
      Announcer : String := "") return Stabbypossum_JSON.Value
   is
      Author : constant String := Actor_ID (Object);
      Actor  : Stabbypossum_JSON.Value;
      Status : Integer := 200;
   begin
      if Author /= "" then
         Status :=
           (if Ada.Strings.Unbounded.To_String (Reader.UID) = ""
            then Stabbypossum_S2S_HTTP.Actor_Request_Unsigned
                   (Config, Author, Actor)
            else Stabbypossum_S2S_HTTP.Actor_Request
                   (Config, Reader, Author, Actor));
         if Status not in 200 .. 299 then
            Stabbypossum_Log.Debug_XULF
              (Context => "status.timeline",
               Event   => "author-unreadable",
               Reason  => "actor-fetch-non-2xx",
               File    =>
                 "src/activitypub/stabbypossum_status_projection-timeline.adb",
               Line    => 66,
               Site    => "xulf-dc02166d-6a6d-4618-a6bd-6fa752477e1b",
               Extra   =>
                 Stabbypossum_Log.Field ("actor", Author)
                 & Stabbypossum_Log.Field ("status", Status)
                 & Stabbypossum_Log.Field
                   ("object",
                    Stabbypossum_Queue_Common.String_Field (Object, "id")),
               Required_Fields => "actor,status,object");
         end if;
      end if;
      return With_Communities
        (Config, Reader,
         Without_Blocked_Quote (Config, Reader, Build_Remote (Config, Object)),
         Object, Announcer);
   end For_Timeline;

end Stabbypossum_Status_Projection.Timeline;
