with Ada.Command_Line;
with Ada.Text_IO;

with Dasyure_JSON; use Dasyure_JSON;

with Dasyure_Status_Projection;

procedure Dasyure_Status_Projection_Selftest is
   use type Dasyure_JSON.Value_Kind;
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Object : Dasyure_JSON.Value := Create_Object;
   Account : Dasyure_JSON.Value := Create_Object;
   Projection : Dasyure_JSON.Value;
   Original_Revision : String (1 .. 64);
begin
   Dasyure_JSON.Set_Field (Object, "id", "https://local.example/alice/p/1");
   Dasyure_JSON.Set_Field (Object, "type", "Note");
   Dasyure_JSON.Set_Field (Object, "attributedTo", "https://local.example/alice");
   Dasyure_JSON.Set_Field (Object, "published", "2026-09-07T12:00:00Z");
   Dasyure_JSON.Set_Field (Object, "content", "hello");
   Dasyure_JSON.Set_Field (Object, "to", "https://www.w3.org/ns/activitystreams#Public");
   Dasyure_JSON.Set_Field (Account, "id", "account-id");
   Dasyure_JSON.Set_Field (Account, "username", "alice");
   Dasyure_JSON.Set_Field (Account, "display_name", "Alice");
   Dasyure_JSON.Set_Field (Account, "acct", "alice@local.example");
   Dasyure_JSON.Set_Field (Account, "avatar", "https://local.example/avatar.png");

   Projection := Dasyure_Status_Projection.Build_Base (Object, Account);
   Check (Dasyure_JSON.Kind (Projection) = Dasyure_JSON.Object_Value, "projection is object");
   Check (Dasyure_JSON.Has_Field (Projection, "account"), "projection has account");
   Check
     (String'(Dasyure_JSON.Get (Dasyure_JSON.Get (Projection, "visibility"))) = "public",
      "projection visibility");
   Check
     (not Dasyure_JSON.Has_Field (Projection, "dasyure_blog_url"),
      "no blog link: the blog is gone");
   Check
     (Dasyure_JSON.Kind (Dasyure_JSON.Get (Projection, "media_attachments"))
       = Dasyure_JSON.Array_Value,
      "projection media array");
   Check
     (Dasyure_JSON.Kind (Dasyure_JSON.Get (Projection, "poll")) = Dasyure_JSON.Null_Value,
      "projection poll null");

   Original_Revision := Dasyure_Status_Projection.Revision (Projection);
   Check
     (Original_Revision = Dasyure_Status_Projection.Revision (Projection),
      "revision deterministic");
   Dasyure_JSON.Set_Field (Projection, "favourited", True);
   Check
     (Original_Revision /= Dasyure_Status_Projection.Revision (Projection),
      "revision covers projection");

   Dasyure_JSON.Set_Field (Object, "tag", Read
        ("[{""type"":""Hashtag"",""name"":""#Test"","
         & """href"":""https://local.example/t/test""},"
         & "{""type"":""Mention"",""name"":""@bob@remote.example"","
         & """href"":""https://remote.example/bob""},"
         & "{""type"":""Emoji"",""name"":"":wave:"","
         & """icon"":{""url"":""https://local.example/wave.png""}}]"));
   Projection := Dasyure_Status_Projection.Build_Base (Object, Account);
   Check (Length (Dasyure_JSON.Value'(Dasyure_JSON.Get (Dasyure_JSON.Get (Projection,
     "tags")))) = 1,
          "projection preserves hashtag");
   Check (Length (Dasyure_JSON.Value'(Dasyure_JSON.Get (Dasyure_JSON.Get (Projection, "mentions")))) = 1,
          "projection preserves mention");
   Check (Length (Dasyure_JSON.Value'(Dasyure_JSON.Get (Dasyure_JSON.Get (Projection,
     "emojis")))) = 1,
          "projection preserves custom emoji");
   Dasyure_JSON.Set_Field (Object, "type", "Question");
   Dasyure_JSON.Set_Field (Object, "endTime", "2099-09-07T12:00:00Z");
   Dasyure_JSON.Set_Field (Object, "oneOf", Read
        ("[{""name"":""Yes"",""replies"":{""totalItems"":2}},"
         & "{""name"":""No"",""replies"":{""totalItems"":3}}]"));
   Projection := Dasyure_Status_Projection.Build_Base (Object, Account);
   Check (Dasyure_JSON.Kind (Dasyure_JSON.Get (Projection, "poll"))
     = Dasyure_JSON.Object_Value,
          "Question exposes usable poll");
   Check (Integer'(Dasyure_JSON.Get (Dasyure_JSON.Get (Dasyure_JSON.Get (Projection, "poll"), "votes_count"))) = 5,
          "poll preserves total votes");
   Check (Length (Dasyure_JSON.Value'(Dasyure_JSON.Get (Dasyure_JSON.Get (Dasyure_JSON.Get (Projection, "poll"), "options")))) = 2,
          "poll preserves both options");

   if Failures /= 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("status projection selftest: OK");
   end if;
end Dasyure_Status_Projection_Selftest;
