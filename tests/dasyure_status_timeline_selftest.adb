--  Every remote status reaches a timeline through For_Timeline: the
--  author is read first, so a post fetched from a group's outbox shows
--  its author's name and not the last segment of the author's URL, and
--  the communities it is in are named: only those the reader follows,
--  and for a post that is not public only one that relayed it.  An
--  author nobody can read is no error: the status still shows.
--
--  A status that quotes another shows the quoted post as the store holds
--  it, or says why not; a quote written here carries the quote's three
--  names, a Link tag and the "RE:" line once, however often it is made.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Dasyure_JSON; use Dasyure_JSON;
with Dasyure_Queue;
with Dasyure_Quote_Helpers;
with Dasyure_Quotes;
with Dasyure_Server_Config;
with Dasyure_Status_Projection.Timeline;
with Dasyure_Storage;

procedure Dasyure_Status_Timeline_Selftest is
   use type Dasyure_JSON.Value_Kind;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Field (Object : Value; Name : String) return String is
     (if Kind (Object) = Object_Value and then Has_Field (Object, Name)
        and then Kind (Get (Object, Name)) = String_Value
      then Get (Get (Object, Name)) else "");

   Config : Dasyure_Server_Config.Server_Config;
   Reader : Dasyure_Storage.User;
   Nobody : Dasyure_Storage.User;

   Group  : constant String := "https://forum.example/category/2";
   Other  : constant String := "https://forum.example/category/3";
   Author : constant String := "https://forum.example/uid/16";

   procedure Store (ID : String; JSON : String) is
   begin
      Check (Dasyure_Storage.Overwrite_Object (Config, ID, Read (JSON)),
             "store " & ID);
   end Store;

   Known   : Value;
   Unknown : Value;
   Result  : Value;

   function Quoting (Quoted_ID : String) return Value is
     (Read
        ("{""id"":""https://forum.example/post/q"",""type"":""Note"","
         & """attributedTo"":""" & Author & ""","
         & """quote"":""" & Quoted_ID & ""","
         & """to"":[""https://www.w3.org/ns/activitystreams#Public""],"
         & """content"":""look"",""published"":""2026-10-15T10:00:00Z""}"));

   function Quote_State (Status : Value) return String is
     (Field (Get (Status, "quote"), "state"));
begin
   Config.Basedir := To_Unbounded_String (Ada.Command_Line.Argument (1));
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Reader.UID := To_Unbounded_String ("alice");
   Reader.Basedir := To_Unbounded_String
     (Ada.Directories.Compose (Ada.Command_Line.Argument (1), "alice"));
   Ada.Directories.Create_Path
     (Ada.Directories.Compose (To_String (Reader.Basedir), "following"));

   Store (Group,
          "{""id"":""" & Group & """,""type"":""Group"","
          & """preferredUsername"":""general"","
          & """inbox"":""" & Group & "/inbox""}");
   Store (Author,
          "{""id"":""" & Author & """,""type"":""Person"","
          & """preferredUsername"":""blackgun"","
          & """inbox"":""" & Author & "/inbox""}");
   Store (Other,
          "{""id"":""" & Other & """,""type"":""Group"","
          & """preferredUsername"":""offtopic"","
          & """inbox"":""" & Other & "/inbox""}");
   Check (Dasyure_Storage.Add_Following
            (Config, Reader, Group, Read ("{""type"":""Accept""}")),
          "alice follows the community");

   Known := Read
     ("{""id"":""https://forum.example/post/1"",""type"":""Note"","
      & """attributedTo"":""" & Author & ""","
      & """audience"":""" & Group & ""","
      & """to"":[""https://www.w3.org/ns/activitystreams#Public""],"
      & """content"":""hello"",""published"":""2026-10-15T10:00:00Z""}");
   Result := Dasyure_Status_Projection.Timeline.For_Timeline
     (Config, Reader, Known, Group);
   Check (Kind (Result) = Object_Value, "known author: a status");
   Check (Field (Get (Result, "account"), "username") = "blackgun",
          "known author: the author's name");
   Check (Has_Field (Result, "instance_community")
          and then Length (Value'(Get (Result, "instance_community"))) = 1
          and then As_String
            (Element (Get (Result, "instance_community"), 1))
              = "@general@forum.example",
          "known author: via the community");

   --  A post that is not public is in a community only if the community
   --  relayed it: naming it is no proof.  One the reader does not follow
   --  is never named.
   declare
      Direct : constant Value := Read
        ("{""id"":""https://forum.example/post/2"",""type"":""Note"","
         & """attributedTo"":""" & Author & ""","
         & """to"":[""https://local.example/alice"",""" & Group & """],"
         & """content"":""psst"",""published"":""2026-10-15T10:00:00Z""}");
      Elsewhere : constant Value := Read
        ("{""id"":""https://forum.example/post/3"",""type"":""Note"","
         & """attributedTo"":""" & Author & ""","
         & """audience"":""" & Other & ""","
         & """to"":[""https://www.w3.org/ns/activitystreams#Public"","""
         & Other & """],"
         & """content"":""hi"",""published"":""2026-10-15T10:00:00Z""}");
   begin
      Result := Dasyure_Status_Projection.Timeline.For_Timeline
        (Config, Reader, Direct);
      Check (not Has_Field (Result, "instance_community"),
             "direct, only addressed: no community");
      Result := Dasyure_Status_Projection.Timeline.For_Timeline
        (Config, Reader, Direct, Group);
      Check (Has_Field (Result, "instance_community")
             and then Length (Value'(Get (Result, "instance_community"))) = 1,
             "direct, relayed: via the community");
      Result := Dasyure_Status_Projection.Timeline.For_Timeline
        (Config, Reader, Elsewhere);
      Check (not Has_Field (Result, "instance_community"),
             "public, a community not followed: no community");
   end;

   --  Nobody reads the federated timeline: the fetch goes unsigned, and
   --  the host does not exist.
   Unknown := Read
     ("{""id"":""https://nowhere.invalid/post/1"",""type"":""Note"","
      & """attributedTo"":""https://nowhere.invalid/uid/36"","
      & """to"":[""https://www.w3.org/ns/activitystreams#Public""],"
      & """content"":""hello"",""published"":""2026-10-15T10:00:00Z""}");
   Result := Dasyure_Status_Projection.Timeline.For_Timeline
     (Config, Nobody, Unknown);
   Check (Kind (Result) = Object_Value, "unreadable author: still a status");
   Check (Field (Get (Result, "account"), "username") = "36",
          "unreadable author: the last segment of the URL");
   Check (not Has_Field (Result, "instance_community"),
          "unreadable author: no community");

   Store ("https://forum.example/post/open",
          "{""id"":""https://forum.example/post/open"",""type"":""Note"","
          & """attributedTo"":""" & Author & ""","
          & """to"":[""https://www.w3.org/ns/activitystreams#Public""],"
          & """content"":""quoted text"","
          & """published"":""2026-10-15T09:00:00Z""}");
   Store ("https://forum.example/post/closed",
          "{""id"":""https://forum.example/post/closed"",""type"":""Note"","
          & """attributedTo"":""" & Author & ""","
          & """to"":[""" & Author & "/followers""],"
          & """content"":""secret"",""published"":""2026-10-15T09:00:00Z""}");

   Result := Dasyure_Status_Projection.Timeline.For_Timeline
     (Config, Reader, Quoting ("https://forum.example/post/open"));
   Check (Quote_State (Result) = "accepted", "quote: accepted");
   Check (Field (Get (Get (Result, "quote"), "quoted_status"), "content")
            = "quoted text",
          "quote: the quoted text inside");
   Check (Field (Get (Get (Get (Result, "quote"), "quoted_status"),
                      "account"), "username") = "blackgun",
          "quote: the quoted author's name");
   Result := Dasyure_Status_Projection.Timeline.For_Timeline
     (Config, Reader, Quoting ("https://forum.example/post/closed"));
   Check (Quote_State (Result) = "unauthorized"
          and then Kind (Get (Get (Result, "quote"), "quoted_status"))
            = Null_Value,
          "quote: a followers-only post is not shown");
   Result := Dasyure_Status_Projection.Timeline.For_Timeline
     (Config, Reader, Quoting ("https://forum.example/post/gone"));
   Check (Quote_State (Result) = "deleted", "quote: a post not stored");

   --  Somebody else's post waits for its author's consent (FEP-044f),
   --  and what the reader sees follows it, both ways.
   declare
      Q      : constant String := "https://forum.example/post/q";
      Target : constant String := "https://other.example/post/1";
      Whose  : constant String := "https://other.example/user/7";
      Item   : Dasyure_Quotes.Quote_Record;
      Seen   : Unbounded_String;

      procedure Now (State : Dasyure_Quote_Helpers.Quote_State) is
      begin
         Check (Dasyure_Quotes.Find (Config, Q, Item), "consent: recorded");
         Item.State := State;
         Check (Dasyure_Quotes.Save (Config, Item), "consent: saved");
         Dasyure_Status_Projection.Refresh_Quote
           (Config, Reader, Result, Seen);
      end Now;
   begin
      Store (Whose,
             "{""id"":""" & Whose & """,""type"":""Person"","
             & """preferredUsername"":""ann"","
             & """inbox"":""" & Whose & "/inbox""}");
      Store (Target,
             "{""id"":""" & Target & """,""type"":""Note"","
             & """attributedTo"":""" & Whose & ""","
             & """to"":[""https://www.w3.org/ns/activitystreams#Public""],"
             & """content"":""her text"","
             & """published"":""2026-10-15T09:00:00Z""}");
      Store (Q, Write (Quoting (Target)));
      Result := Dasyure_Status_Projection.Timeline.For_Timeline
        (Config, Reader, Quoting (Target));
      Check (Quote_State (Result) = "pending"
             and then Kind (Get (Get (Result, "quote"), "quoted_status"))
               = Null_Value,
             "consent: waited for, the post is not shown");
      Now (Dasyure_Quote_Helpers.Accepted);
      Check (Quote_State (Result) = "accepted"
             and then Field (Get (Get (Result, "quote"), "quoted_status"),
                             "content") = "her text",
             "consent: given, the post is shown");
      Now (Dasyure_Quote_Helpers.Revoked);
      Check (Quote_State (Result) = "revoked"
             and then Kind (Get (Get (Result, "quote"), "quoted_status"))
               = Null_Value,
             "consent: taken back, the post is gone");
      Dasyure_Quotes.Forget (Config, Q);
   end;

   Check (not Has_Field (Known, "quote")
          and then not Has_Field
            (Dasyure_Status_Projection.Timeline.For_Timeline
               (Config, Reader, Known, Group), "quote"),
          "no quote: no quote field");

   declare
      Note : Value := Read
        ("{""id"":""https://local.example/alice/p/9"",""type"":""Note"","
         & """content"":""<p>mine</p>"","
         & """contentMap"":{""en"":""<p>mine</p>""},"
         & """tag"":[{""type"":""Hashtag"",""name"":""#x""}]}");
      Once  : Value;
      Twice : Value;
      Q     : constant String := "https://forum.example/post/open";
      Line  : constant String :=
        "<p class=""quote-inline"">RE: <a href=""" & Q & """>" & Q
        & "</a></p>";
   begin
      Once := Dasyure_Queue.Msg_Quote (Note, Q);
      Check (Field (Once, "quote") = Q and then Field (Once, "quoteUri") = Q
             and then Field (Once, "_misskey_quote") = Q,
             "msg quote: three names");
      Check (Field (Once, "content") = Line & "<p>mine</p>",
             "msg quote: RE: line first");
      Check (Field (Get (Once, "contentMap"), "en") = Line & "<p>mine</p>",
             "msg quote: RE: line in contentMap");
      Check (Length (Value'(Get (Once, "tag"))) = 2
             and then Field (Element (Get (Once, "tag"), 2), "href") = Q,
             "msg quote: a Link tag");
      Twice := Dasyure_Queue.Msg_Quote (Once, Q);
      Check (Write (Twice) = Write (Once), "msg quote: twice is once");
      Note := Dasyure_Queue.Msg_Quote (Note, "");
      Check (not Has_Field (Note, "quote"), "msg quote: no id, no quote");
   end;

   --  A reaction a remote delivers twice is taken twice: the second copy
   --  finds the first and is done.
   declare
      Reaction : constant Value := Read
        ("{""id"":""https://forum.example/activities/r1"","
         & """type"":""EmojiReact"",""actor"":""" & Author & ""","
         & """object"":""https://forum.example/post/1"",""content"":""x""}");
   begin
      Check (Dasyure_Storage.Add_Emoji_React
               (Config, "https://forum.example/post/1", Reaction),
             "emoji reaction: taken");
      Check (Dasyure_Storage.Add_Emoji_React
               (Config, "https://forum.example/post/1", Reaction),
             "emoji reaction: taken again");
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("status timeline selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Status_Timeline_Selftest;
