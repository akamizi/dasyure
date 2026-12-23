--  Who may quote whom (FEP-044f): the rules, and the records kept of the
--  consent asked, given, refused and taken back.

with Ada.Command_Line;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Dasyure_JSON; use Dasyure_JSON;
with Dasyure_Quote_Helpers; use Dasyure_Quote_Helpers;
with Dasyure_Quotes;
with Dasyure_Server_Config;

procedure Dasyure_Quotes_Selftest is
   use type Dasyure_JSON.Value_Kind;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Config : Dasyure_Server_Config.Server_Config;
   Alice  : constant String := "https://local.example/alice";
   Post   : constant String := Alice & "/p/1";
   Bob    : constant String := "https://far.example/bob";
   Quote  : constant String := "https://far.example/bob/9";
   Other  : constant String := "https://far.example/bob/10";
   Stamp  : constant String := "https://far.example/stamps/1";
   Mine   : constant String := Alice & "/p/2";
   Theirs : constant String := "https://far.example/bob/1";

   Item, Found : Dasyure_Quotes.Quote_Record;

   function State (Quote_ID, Target, Author, Target_Author : String)
     return Quote_State is
     (Dasyure_Quotes.Current_State
        (Config, Quote_ID, Target, Author, Target_Author));
begin
   Config.Basedir := To_Unbounded_String (Ada.Command_Line.Argument (1));
   Config.Baseurl := To_Unbounded_String ("https://local.example");

   --  The setting: a name it does not know is not a "no".
   Check (Policy_Of ("") = Everyone, "policy: unset is everyone");
   Check (Policy_Of ("everyone") = Everyone, "policy: everyone");
   Check (Policy_Of ("followers") = Followers_Only, "policy: followers");
   Check (Policy_Of ("nobody") = Nobody, "policy: nobody");
   for P in Quote_Policy loop
      Check (Policy_Of (Name_Of (P)) = P, "policy: name of " & P'Image);
   end loop;

   --  Who may quote.
   Check (May_Quote (Everyone, Open => True, Same_Author => False,
                     Follower => False, Refused => False),
          "everyone may quote an open post");
   Check (not May_Quote (Everyone, Open => False, Same_Author => False,
                         Follower => True, Refused => False),
          "nobody else quotes a post that is not public");
   Check (not May_Quote (Everyone, Open => True, Same_Author => False,
                         Follower => True, Refused => True),
          "a quote taken back is not granted again");
   Check (May_Quote (Followers_Only, Open => True, Same_Author => False,
                     Follower => True, Refused => False)
          and then not May_Quote
            (Followers_Only, Open => True, Same_Author => False,
             Follower => False, Refused => False),
          "followers only: a follower and nobody else");
   Check (not May_Quote (Nobody, Open => True, Same_Author => False,
                         Follower => True, Refused => False)
          and then May_Quote
            (Nobody, Open => True, Same_Author => True,
             Follower => False, Refused => False),
          "nobody: the author alone");

   --  A stamp says exactly this quote, of exactly this post, by its author.
   Check (Valid_Stamp (True, True, True, True, True), "stamp: valid");
   Check (not Valid_Stamp (False, True, True, True, True)
          and then not Valid_Stamp (True, False, True, True, True)
          and then not Valid_Stamp (True, True, False, True, True)
          and then not Valid_Stamp (True, True, True, False, True)
          and then not Valid_Stamp (True, True, True, True, False),
          "stamp: any one thing wrong");

   --  An answer moves a quote that waits for one, and no other.
   Check (After (Pending, Granted) = Accepted
          and then After (Pending, Denied) = Rejected
          and then After (Accepted, Withdrawn) = Revoked
          and then After (Accepted, Denied) = Rejected,
          "answers taken");
   Check (After (Revoked, Granted) = Revoked
          and then After (Rejected, Granted) = Rejected
          and then After (Pending, Withdrawn) = Revoked,
          "a no is not undone by a late yes");

   --  The record.
   Check (not Dasyure_Quotes.Find (Config, Quote, Found), "no record yet");
   Check (State (Mine, Theirs, Alice, Bob) = Pending,
          "no record: someone else's post waits");
   Check (State (Mine, Post, Alice, Alice) = Accepted,
          "no record: one's own post does not");
   Item := (Quote  => To_Unbounded_String (Mine),
            Target => To_Unbounded_String (Theirs),
            Author => To_Unbounded_String (Bob),
            Stamp  => To_Unbounded_String (Stamp),
            State  => Accepted,
            Checked => 1_790_000_000);
   Check (Dasyure_Quotes.Save (Config, Item), "save");
   Check (Dasyure_Quotes.Find (Config, Mine, Found) and then
          Dasyure_Quotes."=" (Found, Item), "find: what was saved");
   Check (State (Mine, Theirs, Alice, Bob) = Accepted, "recorded: accepted");
   Check (State (Mine, "https://far.example/bob/other", Alice, Bob)
            = Pending,
          "the consent is for one post, not for its author");
   Check (Dasyure_Quotes.Find_By_Stamp (Config, Stamp, Found)
          and then To_String (Found.Quote) = Mine, "find by stamp");
   Check (not Dasyure_Quotes.Find_By_Stamp (Config, Stamp & "x", Found),
          "an unknown stamp");
   Item.State := Revoked;
   Check (Dasyure_Quotes.Save (Config, Item)
          and then State (Mine, Theirs, Alice, Bob) = Revoked,
          "taken back");
   Dasyure_Quotes.Forget (Config, Mine);
   Check (not Dasyure_Quotes.Find (Config, Mine, Found)
          and then not Dasyure_Quotes.Find_By_Stamp (Config, Stamp, Found),
          "forgotten, with its stamp");

   --  A quote met for the first time waits, and says what to do: a stamp
   --  of theirs to read, a request of ours to send, or nothing.
   declare
      Due : Unbounded_String;

      procedure Take (ID : String) is
      begin
         Append (Due, ID & " ");
      end Take;

      function Due_Now return String is
      begin
         Due := Null_Unbounded_String;
         Dasyure_Quotes.For_Each_Due (Config, 5, Take'Access);
         return To_String (Due);
      end Due_Now;
      Carol : constant String := "https://third.example/carol";
      Hers  : constant String := Carol & "/1";
   begin
      Dasyure_Quotes.Expect (Config, Quote, Hers, Bob, Bob, "");
      Check (not Dasyure_Quotes.Find (Config, Quote, Found),
             "expect: one's own post needs no record");
      Dasyure_Quotes.Expect (Config, Quote, Hers, Bob, Carol, "");
      Check (Dasyure_Quotes.Find (Config, Quote, Found)
             and then Found.State = Pending and then Due_Now = "",
             "expect: theirs with no stamp waits, nothing to do");
      Dasyure_Quotes.Expect (Config, Quote, Hers, Bob, Carol, Carol & "/s");
      Check (Dasyure_Quotes.Find (Config, Quote, Found)
             and then Found.State = Pending
             and then Found.Stamp = Carol & "/s"
             and then Due_Now = Quote & " ",
             "expect: a stamp of theirs is to be read");
      Found.State := Accepted;
      Check (Dasyure_Quotes.Save (Config, Found), "expect: save");
      Dasyure_Quotes.Done (Config, Quote);
      Dasyure_Quotes.Expect (Config, Quote, Hers, Bob, Carol, Carol & "/s");
      Check (Dasyure_Quotes.Find (Config, Quote, Found)
             and then Found.State = Accepted and then Due_Now = "",
             "expect: a stamp already read is not read again");
      Dasyure_Quotes.Expect (Config, Quote, Hers, Bob, Carol, "");
      Check (Dasyure_Quotes.Find (Config, Quote, Found)
             and then Found.State = Pending,
             "expect: a stamp taken out of the post counts no more");
      Dasyure_Quotes.Expect (Config, Quote, Theirs, Carol, Bob, "");
      Check (Dasyure_Quotes.Find (Config, Quote, Found)
             and then Found.Target = Theirs and then Found.Author = Bob,
             "expect: another post quoted, another consent");
      Dasyure_Quotes.Forget (Config, Quote);
      Dasyure_Quotes.Expect (Config, Mine, Theirs, Alice, Bob, "");
      Check (Due_Now = Mine & " ", "expect: ours is to be asked for");
      Dasyure_Quotes.Forget (Config, Mine);
      Check (Due_Now = "", "expect: forgotten, nothing to do");
      --  What a post says of a stamp of ours proves nothing.
      Dasyure_Quotes.Expect
        (Config, Quote, Post, Bob, Alice,
         Dasyure_Quotes.Stamp_ID (Alice, Quote));
      Check (Dasyure_Quotes.Find (Config, Quote, Found)
             and then Found.State = Pending and then Found.Stamp = ""
             and then Due_Now = "",
             "expect: a stamp of ours never given");
      Dasyure_Quotes.Forget (Config, Quote);
   end;

   --  The stamp given here.
   Item := (Quote  => To_Unbounded_String (Quote),
            Target => To_Unbounded_String (Post),
            Author => To_Unbounded_String (Alice),
            Stamp  => To_Unbounded_String
              (Dasyure_Quotes.Stamp_ID (Alice, Quote)),
            State  => Accepted,
            Checked => 1_790_000_000);
   Check (Dasyure_Quotes.Save (Config, Item), "save a stamp of ours");
   declare
      ID  : constant String := To_String (Item.Stamp);
      Key : constant String := ID (ID'Last - 31 .. ID'Last);
      Doc : Value;
   begin
      Check (ID (ID'First .. ID'Last - 32) = Alice & "/q/",
             "stamp: under its author");
      Check (Dasyure_Quotes.Find_Given (Config, Alice, Key, Found),
             "stamp: served");
      Check (not Dasyure_Quotes.Find_Given
               (Config, "https://local.example/carol", Key, Found),
             "stamp: not under another author");
      Check (not Dasyure_Quotes.Find_Given
               (Config, Alice, "../../user/alice/user", Found),
             "stamp: a key that is no key");
      Doc := Dasyure_Quotes.Stamp_JSON (Item);
      Check (String'(Get (Doc, "type")) = "QuoteAuthorization"
             and then String'(Get (Doc, "id")) = ID
             and then String'(Get (Doc, "attributedTo")) = Alice
             and then String'(Get (Doc, "interactingObject")) = Quote
             and then String'(Get (Doc, "interactionTarget")) = Post
             and then Kind (Get (Doc, "@context")) = Array_Value,
             "stamp: the document");
      Check (Dasyure_Quotes.Is_Stamp_Of
               (Doc, ID, Quote, Post, Alice), "stamp: reads back valid");
      Check (not Dasyure_Quotes.Is_Stamp_Of (Doc, ID, Other, Post, Alice),
             "stamp: not for another quote");
      Check (not Dasyure_Quotes.Is_Stamp_Of
               (Doc, ID, Quote, Post, Bob), "stamp: not by another author");
      Set_Field (Doc, "id", String'("https://evil.example/s"));
      Check (not Dasyure_Quotes.Is_Stamp_Of
               (Doc, ID, Quote, Post, Alice), "stamp: another id inside");
      Item.State := Revoked;
      Check (Dasyure_Quotes.Save (Config, Item)
             and then not Dasyure_Quotes.Find_Given
               (Config, Alice, Key, Found),
             "stamp: taken back, not served");
   end;
   --  A stamp on somebody else's host says nothing about its author.
   declare
      Doc : Value;
   begin
      Item.Stamp := To_Unbounded_String ("https://evil.example/s");
      Doc := Dasyure_Quotes.Stamp_JSON (Item);
      Check (not Dasyure_Quotes.Is_Stamp_Of
               (Doc, "https://evil.example/s", Quote, Post, Alice),
             "stamp: from another host");
   end;

   --  What a post says of it.
   declare
      function Allowed (P : Quote_Policy) return String is
         Doc : constant Value :=
           Dasyure_Quotes.Interaction_Policy (Alice, P);
         List : constant Value :=
           Get (Get (Doc, "canQuote"), "automaticApproval");
      begin
         return (if Length (List) = 1 then Get (Get (List, 1)) else "?");
      end Allowed;
   begin
      Check (Allowed (Everyone)
               = "https://www.w3.org/ns/activitystreams#Public",
             "post policy: public");
      Check (Allowed (Followers_Only) = Alice & "/followers",
             "post policy: followers");
      Check (Allowed (Nobody) = Alice, "post policy: the author");
   end;

   --  The quoted post, by any of its names.
   Check (Dasyure_Quotes.Quoted_ID
            (Read ("{""quote"":""" & Post & """}")) = Post
          and then Dasyure_Quotes.Quoted_ID
            (Read ("{""_misskey_quote"":""" & Post & """}")) = Post
          and then Dasyure_Quotes.Quoted_ID
            (Read ("{""quote"":""javascript:1""}")) = "",
          "quoted id");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("quotes selftest: ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Quotes_Selftest;
