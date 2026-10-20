--  The group rules against a fake port: which followed actors are groups,
--  which announced content is accepted, which group a reply goes to, and
--  what an unreachable group actor does to an announce.

with Ada.Command_Line;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Native_JSON_Values; use Native_JSON_Values;
with Stabbypossum_Groups.Federation;
with Stabbypossum_Groups.Port;

procedure Stabbypossum_Groups_Selftest is
   package Fed renames Stabbypossum_Groups.Federation;
   package Port renames Stabbypossum_Groups.Port;
   use type Fed.Embedded_Group_Result;
   use type Port.Fetch_Result;

   Group  : constant String := "https://lemmy.example/c/economia";
   Person : constant String := "https://masto.example/users/ada";
   Post   : constant String := "https://lemmy.example/post/1";

   package Fakes is
      type Fake is new Stabbypossum_Groups.Port.Instance with record
         Store     : Value;  --  id -> object
         Follows   : Value;  --  array of ids
         Announces : Value;  --  array of ids
         Fetch     : Stabbypossum_Groups.Port.Fetch_Result := Stabbypossum_Groups.Port.Unreachable;
      end record;

      overriding function Reader_UID (P : Fake) return String;

      overriding function Stored_Object
        (P : Fake; ID : String; Object : out Value) return Boolean;

      overriding function Is_Following (P : Fake; Actor : String) return Boolean;

      overriding function Followed_Actor
        (P : Fake; Actor : String; Object : out Value) return Boolean;

      overriding function Following (P : Fake) return Value;

      overriding function Announcers (P : Fake; Object_ID : String) return Value;

      overriding procedure Fetch_Actor
        (P      : Fake;
         Actor  : String;
         Object : out Value;
         Status : out Integer;
         Result : out Stabbypossum_Groups.Port.Fetch_Result);

      overriding function Safe_URI (P : Fake; URI : String) return Boolean;

      overriding function Same_Host
        (P : Fake; Left, Right : String) return Boolean;

      overriding procedure Log
        (P               : Fake;
         Severity        : Stabbypossum_Groups.Port.Level;
         Context         : String;
         Event           : String;
         Reason          : String;
         File            : String;
         Line            : Natural;
         Site            : String := "";
         Extra           : String := "";
         Required_Fields : String := "");

      overriding function Field (P : Fake; Name, Data : String) return String;

      overriding function Field
        (P : Fake; Name : String; Data : Integer) return String;
   end Fakes;

   package body Fakes is
      use type Stabbypossum_Groups.Port.Fetch_Result;

      overriding function Reader_UID (P : Fake) return String is ("tester");

      overriding function Stored_Object
        (P : Fake; ID : String; Object : out Value) return Boolean is
      begin
         if Has_Field (P.Store, ID) then
            Object := Field (P.Store, ID);
            return True;
         end if;
         Object := Create_Null;
         return False;
      end Stored_Object;

      overriding function Is_Following (P : Fake; Actor : String) return Boolean is
      begin
         for I in 1 .. Length (P.Follows) loop
            if As_String (Element (P.Follows, I)) = Actor then
               return True;
            end if;
         end loop;
         return False;
      end Is_Following;

      overriding function Followed_Actor
        (P : Fake; Actor : String; Object : out Value) return Boolean is
        (P.Is_Following (Actor) and then P.Stored_Object (Actor, Object));

      overriding function Following (P : Fake) return Value is (P.Follows);

      overriding function Announcers (P : Fake; Object_ID : String) return Value is
        (P.Announces);

      overriding procedure Fetch_Actor
        (P      : Fake;
         Actor  : String;
         Object : out Value;
         Status : out Integer;
         Result : out Stabbypossum_Groups.Port.Fetch_Result) is
      begin
         Result := P.Fetch;
         Status := (case P.Fetch is when Stabbypossum_Groups.Port.Fetched => 200,
                    when Stabbypossum_Groups.Port.Refused => 403, when Stabbypossum_Groups.Port.Unreachable
                      => 0);
         Object := (if Has_Field (P.Store, Actor) and then P.Fetch = Stabbypossum_Groups.Port.Fetched
                    then Field (P.Store, Actor) else Create_Null);
      end Fetch_Actor;

      overriding function Safe_URI (P : Fake; URI : String) return Boolean is
        (URI'Length > 8 and then URI (URI'First .. URI'First + 7) = "https://");

      --  The host of an https URI: what lies between the scheme and the
      --  next slash.
      overriding function Same_Host
        (P : Fake; Left, Right : String) return Boolean
      is
         function Host (URI : String) return String is
         begin
            if URI'Length <= 8 then
               return "";
            end if;
            for I in URI'First + 8 .. URI'Last loop
               if URI (I) = '/' then
                  return URI (URI'First + 8 .. I - 1);
               end if;
            end loop;
            return URI (URI'First + 8 .. URI'Last);
         end Host;
      begin
         return Host (Left) /= "" and then Host (Left) = Host (Right);
      end Same_Host;

      overriding procedure Log
        (P               : Fake;
         Severity        : Stabbypossum_Groups.Port.Level;
         Context         : String;
         Event           : String;
         Reason          : String;
         File            : String;
         Line            : Natural;
         Site            : String := "";
         Extra           : String := "";
         Required_Fields : String := "") is null;

      overriding function Field (P : Fake; Name, Data : String) return String is
        (Name & "=" & Data & " ");

      overriding function Field
        (P : Fake; Name : String; Data : Integer) return String is
        (Name & "=" & Integer'Image (Data) & " ");
   end Fakes;

   use Fakes;

   Failures : Natural := 0;

   procedure Check (OK : Boolean; Name : String) is
   begin
      if not OK then
         Ada.Text_IO.Put_Line ("FAIL " & Name);
         Failures := Failures + 1;
      end if;
   end Check;

   Group_Actor : constant String :=
     "{""id"":""" & Group & """,""type"":""Group""}";
   Person_Actor : constant String :=
     "{""id"":""" & Person & """,""type"":""Person""}";

   function Page (Audience : String) return Value is
     (Read ("{""id"":""" & Post & """,""type"":""Page"",""name"":""t"","
            & """attributedTo"":""" & Person & ""","
            & """audience"":""" & Audience & ""","
            & """to"":[""" & Group & """,""https://www.w3.org/ns/"
            & "activitystreams#Public""]}"));

   function Create_Of (Object : Value) return Value is
     (With_Field
        (Read ("{""id"":""https://lemmy.example/activities/create/1"","
               & """type"":""Create"",""actor"":""" & Person & """}"),
         "object", Object));

   function Reader
     (Follows_Group : Boolean;
      Group_Stored  : Boolean := True) return Fake
   is
      Store : constant Value :=
        Read ("{""" & Person & """:" & Person_Actor
              & (if Group_Stored
                 then ",""" & Group & """:" & Group_Actor else "")
              & "}");
      Follows : constant Value :=
        Read ("[""" & Person & """,""https://gone.example/u/x"""
              & (if Follows_Group then ",""" & Group & """" else "") & "]");
   begin
      return (Store => Store, Follows => Follows,
              Announces => Read ("[""" & Group & """]"),
              Fetch => Port.Unreachable);
   end Reader;

   Content : Value;
   Canonical : Unbounded_String;
   Result : Fed.Embedded_Group_Result;
begin
   --  Followed groups: only the cached Group, not the person nor the
   --  actor that was never cached.
   declare
      Groups : constant Value := Fed.Followed_Groups (Reader (True));
   begin
      Check (Length (Groups) = 1, "one followed group");
      Check (Length (Groups) = 1
             and then As_String (Field (Element (Groups, 1), "id")) = Group,
             "the followed group is the Group actor");
   end;

   --  Transport: a Create from a followed group, addressed to it.
   Check (Fed.Is_Validated_Transport
            (Reader (True), Group, Read (Group_Actor), Create_Of (Page (Group))),
          "announced Create accepted");
   Check (not Fed.Is_Validated_Transport
            (Reader (False), Group, Read (Group_Actor), Create_Of (Page (Group))),
          "transport from an unfollowed group refused");
   --  The form is not judged: the servers that host groups do not agree
   --  on audience, addressing or attribution.
   Check (Fed.Is_Validated_Transport
            (Reader (True), Group, Read (Group_Actor),
             Create_Of (Page ("https://other.example/c/x"))),
          "a group's content is its own whatever audience it names");
   Check (not Fed.Is_Validated_Transport
            (Reader (True), Group, Read (Person_Actor), Page (Group)),
          "a person is not a group");

   --  Replies go to the group that announced the parent.
   Check (Fed.Reply_Audience (Reader (True), Page (Group)) = Group,
          "reply addressed to the announcing group");
   Check (Fed.Reply_Audience (Reader (False), Page (Group)) = Group,
          "a reply reaches the community the parent declares, unfollowed");
   Check (Fed.Reply_Audience
            (Reader (False), Page ("https://other.example/c/x")) = "",
          "an audience that is not a known group gets no community");
   --  Mastodon posts in a community: no audience, the Group only in cc,
   --  and no announce on record (the outbox backfill keeps none).
   declare
      Toot : constant Value :=
        Read ("{""id"":""https://masto.example/s/1"",""type"":""Note"","
              & """to"":[""https://www.w3.org/ns/activitystreams#Public""],"
              & """cc"":[""" & Person & "/followers"",""" & Group & """]}");
      Plain : Fake := Reader (True);
   begin
      Plain.Announces := Create_Array;
      Check (Fed.Reply_Audience (Plain, Toot) = Group,
             "a reply reaches the followed group the parent is addressed to");
      Plain := Reader (False);
      Plain.Announces := Create_Array;
      Check (Fed.Reply_Audience (Plain, Toot) = "",
             "an addressed group not followed is not taken from to or cc");
   end;

   --  Whose message is it: the Group that relayed it, or the Group its
   --  audience names; a person's post, or an unknown audience, is nobody's.
   Check (Fed.Community_Of (Reader (True), Page ("https://other.example/c/x"),
                            Announcer => Group) = Group,
          "a message a Group relays is that Group's");
   Check (Fed.Community_Of (Reader (False), Page (Group)) = Group,
          "a message whose audience is a Group is that Group's");
   Check (Fed.Community_Of (Reader (True), Page ("https://other.example/c/x"),
                            Announcer => Person) = "",
          "a person relaying it does not make it a community's");
   Check (Fed.Community_Of
            (Reader (True), Read ("{""id"":""" & Post & """,""type"":""Note""}"))
          = "",
          "a message with no audience is nobody's");
   Check (Fed.Community_Of
            (Reader (True, Group_Stored => False), Page (Group)) = "",
          "a Group never stored is not one to sort by");

   --  Embedded announce.
   Fed.Resolve_Embedded_Announce
     (Reader (True), Group, Page (Group), Content, Canonical, Result);
   Check (Result = Fed.Embedded_Validated, "embedded page validated");
   Check (To_String (Canonical) = Post, "canonical id is the post");

   Fed.Resolve_Embedded_Announce
     (Reader (True), Group, Page ("https://other.example/c/x"),
      Content, Canonical, Result);
   Check (Result = Fed.Embedded_Validated,
          "a page on the group's host is taken whatever audience it names");

   --  A post hosted elsewhere is read from where it lives: a group can
   --  relay anyone's words, but not write them.
   Fed.Resolve_Embedded_Announce
     (Reader (True), Group,
      Create_Of (Read ("{""id"":""https://masto.example/statuses/9"","
                       & """type"":""Page"",""attributedTo"":"""
                       & Person & """}")),
      Content, Canonical, Result);
   Check (Result = Fed.Embedded_Fetch_Origin,
          "a post on another host is fetched from there");
   Check (To_String (Canonical) = "https://masto.example/statuses/9",
          "and its own id is what is fetched");
   Check (Kind (Content) = Null_Value, "the group's copy is not kept");

   Fed.Resolve_Embedded_Announce
     (Reader (True), Group,
      Read ("{""id"":""https://lemmy.example/post/2"",""type"":""Question"","
            & """attributedTo"":""" & Person & """}"),
      Content, Canonical, Result);
   Check (Result = Fed.Embedded_Validated, "a community's poll is group content");

   Fed.Resolve_Embedded_Announce
     (Reader (False), Group, Page (Group), Content, Canonical, Result);
   Check (Result = Fed.Embedded_Not_Applicable, "unfollowed group not applicable");

   Fed.Resolve_Embedded_Announce
     (Reader (True, Group_Stored => False), Group, Page (Group),
      Content, Canonical, Result);
   Check (Result = Fed.Embedded_Store_Failed, "unreachable group actor waits");

   declare
      Refusing : Fake := Reader (True, Group_Stored => False);
   begin
      Refusing.Fetch := Port.Refused;
      Fed.Resolve_Embedded_Announce
        (Refusing, Group, Page (Group), Content, Canonical, Result);
      Check (Result = Fed.Embedded_Store_Failed, "refused group actor waits");
   end;

   Fed.Resolve_Embedded_Announce
     (Reader (True), Group, Read ("{""type"":""Like""}"), Content, Canonical,
      Result);
   Check (Result = Fed.Embedded_Not_Applicable, "a Like is not group content");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("groups self-test ok");
   else
      Ada.Text_IO.Put_Line ("groups self-test failed:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Groups_Selftest;
