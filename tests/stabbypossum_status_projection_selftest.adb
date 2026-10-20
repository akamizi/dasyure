with Ada.Command_Line;
with Ada.Text_IO;

with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_Status_Projection;

procedure Stabbypossum_Status_Projection_Selftest is
   use type Stabbypossum_JSON.Value_Kind;
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Object : Stabbypossum_JSON.Value := Create_Object;
   Account : Stabbypossum_JSON.Value := Create_Object;
   Projection : Stabbypossum_JSON.Value;
   Original_Revision : String (1 .. 64);
begin
   Stabbypossum_JSON.Set_Field (Object, "id", "https://local.example/alice/p/1");
   Stabbypossum_JSON.Set_Field (Object, "type", "Note");
   Stabbypossum_JSON.Set_Field (Object, "attributedTo", "https://local.example/alice");
   Stabbypossum_JSON.Set_Field (Object, "published", "2026-09-07T12:00:00Z");
   Stabbypossum_JSON.Set_Field (Object, "content", "hello");
   Stabbypossum_JSON.Set_Field (Object, "to", "https://www.w3.org/ns/activitystreams#Public");
   Stabbypossum_JSON.Set_Field (Account, "id", "account-id");
   Stabbypossum_JSON.Set_Field (Account, "username", "alice");
   Stabbypossum_JSON.Set_Field (Account, "display_name", "Alice");
   Stabbypossum_JSON.Set_Field (Account, "acct", "alice@local.example");
   Stabbypossum_JSON.Set_Field (Account, "avatar", "https://local.example/avatar.png");

   Projection := Stabbypossum_Status_Projection.Build_Base (Object, Account);
   Check (Stabbypossum_JSON.Kind (Projection) = Stabbypossum_JSON.Object_Value, "projection is object");
   Check (Stabbypossum_JSON.Has_Field (Projection, "account"), "projection has account");
   Check
     (String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Projection, "visibility"))) = "public",
      "projection visibility");
   Check
     (not Stabbypossum_JSON.Has_Field (Projection, "stabbypossum_blog_url"),
      "no blog link: the blog is gone");
   Check
     (Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Projection, "media_attachments"))
       = Stabbypossum_JSON.Array_Value,
      "projection media array");
   Check
     (Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Projection, "poll")) = Stabbypossum_JSON.Null_Value,
      "projection poll null");

   Original_Revision := Stabbypossum_Status_Projection.Revision (Projection);
   Check
     (Original_Revision = Stabbypossum_Status_Projection.Revision (Projection),
      "revision deterministic");
   Stabbypossum_JSON.Set_Field (Projection, "favourited", True);
   Check
     (Original_Revision /= Stabbypossum_Status_Projection.Revision (Projection),
      "revision covers projection");

   Stabbypossum_JSON.Set_Field (Object, "tag", Read
        ("[{""type"":""Hashtag"",""name"":""#Test"","
         & """href"":""https://local.example/t/test""},"
         & "{""type"":""Mention"",""name"":""@bob@remote.example"","
         & """href"":""https://remote.example/bob""},"
         & "{""type"":""Emoji"",""name"":"":wave:"","
         & """icon"":{""url"":""https://local.example/wave.png""}}]"));
   Projection := Stabbypossum_Status_Projection.Build_Base (Object, Account);
   Check (Length (Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Projection,
     "tags")))) = 1,
          "projection preserves hashtag");
   Check (Length (Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Projection, "mentions")))) = 1,
          "projection preserves mention");
   Check (Length (Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Projection,
     "emojis")))) = 1,
          "projection preserves custom emoji");
   Stabbypossum_JSON.Set_Field (Object, "type", "Question");
   Stabbypossum_JSON.Set_Field (Object, "endTime", "2099-09-07T12:00:00Z");
   Stabbypossum_JSON.Set_Field (Object, "oneOf", Read
        ("[{""name"":""Yes"",""replies"":{""totalItems"":2}},"
         & "{""name"":""No"",""replies"":{""totalItems"":3}}]"));
   Projection := Stabbypossum_Status_Projection.Build_Base (Object, Account);
   Check (Stabbypossum_JSON.Kind (Stabbypossum_JSON.Get (Projection, "poll"))
     = Stabbypossum_JSON.Object_Value,
          "Question exposes usable poll");
   Check (Integer'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Projection, "poll"), "votes_count"))) = 5,
          "poll preserves total votes");
   Check (Length (Stabbypossum_JSON.Value'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Stabbypossum_JSON.Get (Projection, "poll"), "options")))) = 2,
          "poll preserves both options");

   if Failures /= 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("status projection selftest: OK");
   end if;
end Stabbypossum_Status_Projection_Selftest;
