with Ada.Strings.Unbounded;

with Dasyure_Counter_Delivery;
with Dasyure_Group_Port;
with Dasyure_Groups.Federation;
with Dasyure_Log;
with Dasyure_Queue_Common;
with Dasyure_S2S_HTTP;

package body Dasyure_Status_Projection.Timeline is
   use type Dasyure_JSON.Value_Kind;

   --  For the web UI only: "via @group@host, ..." beside the author, the
   --  communities the reader follows that the post is in; clients ignore
   --  the field.  A post that is neither public nor unlisted is in one
   --  only when it relayed the post.
   function With_Communities
     (Config     : Dasyure_Server_Config.Server_Config;
      Reader     : Dasyure_Storage.User;
      Projection : Dasyure_JSON.Value;
      Object     : Dasyure_JSON.Value;
      Announcer  : String) return Dasyure_JSON.Value
   is
      Communities : constant Dasyure_JSON.Value :=
        Dasyure_Groups.Federation.Communities_Of
          (Dasyure_Group_Port.For_Reader (Config, Reader),
           Object, Announcer,
           Only_Relayed =>
             Dasyure_Queue_Common.String_Field (Projection, "visibility")
               not in "public" | "unlisted");
      Handles : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
      Result  : Dasyure_JSON.Value := Projection;
   begin
      if Dasyure_JSON.Kind (Projection) /= Dasyure_JSON.Object_Value
        or else Dasyure_JSON.Length (Communities) = 0
      then
         return Projection;
      end if;
      for Index in 1 .. Dasyure_JSON.Length (Communities) loop
         Dasyure_JSON.Append
           (Handles,
            Dasyure_JSON.Create
              (Dasyure_Counter_Delivery.Handle_Of
                 (Config,
                  Dasyure_JSON.As_String
                    (Dasyure_JSON.Element (Communities, Index)))));
      end loop;
      Dasyure_JSON.Set_Field (Result, "instance_community", Handles);
      return Result;
   end With_Communities;

   function For_Timeline
     (Config    : Dasyure_Server_Config.Server_Config;
      Reader    : Dasyure_Storage.User;
      Object    : Dasyure_JSON.Value;
      Announcer : String := "") return Dasyure_JSON.Value
   is
      Author : constant String := Actor_ID (Object);
      Actor  : Dasyure_JSON.Value;
      Status : Integer := 200;
   begin
      if Author /= "" then
         Status :=
           (if Ada.Strings.Unbounded.To_String (Reader.UID) = ""
            then Dasyure_S2S_HTTP.Actor_Request_Unsigned
                   (Config, Author, Actor)
            else Dasyure_S2S_HTTP.Actor_Request
                   (Config, Reader, Author, Actor));
         if Status not in 200 .. 299 then
            Dasyure_Log.Debug_XULF
              (Context => "status.timeline",
               Event   => "author-unreadable",
               Reason  => "actor-fetch-non-2xx",
               File    =>
                 "src/activitypub/dasyure_status_projection-timeline.adb",
               Line    => 66,
               Site    => "xulf-dc02166d-6a6d-4618-a6bd-6fa752477e1b",
               Extra   =>
                 Dasyure_Log.Field ("actor", Author)
                 & Dasyure_Log.Field ("status", Status)
                 & Dasyure_Log.Field
                   ("object",
                    Dasyure_Queue_Common.String_Field (Object, "id")),
               Required_Fields => "actor,status,object");
         end if;
      end if;
      return With_Communities
        (Config, Reader,
         Without_Blocked_Quote (Config, Reader, Build_Remote (Config, Object)),
         Object, Announcer);
   end For_Timeline;

end Dasyure_Status_Projection.Timeline;
