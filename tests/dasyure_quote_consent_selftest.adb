--  The messages of consent to a quote (FEP-044f): what is asked, answered
--  and taken back, and what of it is believed.

with Ada.Text_IO;
with Ada.Command_Line;

with Dasyure_JSON; use Dasyure_JSON;
with Dasyure_Quote_Consent; use Dasyure_Quote_Consent;
with Dasyure_Quotes;

procedure Dasyure_Quote_Consent_Selftest is
   use type Dasyure_JSON.Value_Kind;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Alice  : constant String := "https://local.example/alice";
   Bob    : constant String := "https://far.example/bob";
   Post   : constant String := Bob & "/1";
   Quote  : constant String := Alice & "/p/2";
   Stamp  : constant String := Bob & "/stamps/1";

   Note : constant Value := Read
     ("{""@context"":""https://www.w3.org/ns/activitystreams"","
      & """type"":""Note"",""id"":""" & Quote & ""","
      & """attributedTo"":""" & Alice & """,""content"":""look"","
      & """quote"":""" & Post & """,""quoteUri"":""" & Post & """}");

   function First_To (Message : Value) return String is
     (if Kind (Field (Message, "to")) = Array_Value
        and then Length (Field (Message, "to")) = 1
      then Get (Get (Field (Message, "to"), 1)) else "");

   Asked    : constant Value := Msg_Request (Note, Post, Bob);
   Yes      : constant Value := Msg_Answer (Asked, Quote, Bob, Stamp);
   No       : constant Value := Msg_Answer (Asked, Quote, Bob, "");
   Back     : constant Value := Msg_Withdrawal (Stamp, Bob, Alice);
   Stamped  : constant Value := With_Stamp (Note, Stamp);
   Answers  : constant array (1 .. 2) of Value := (Yes, No);
begin
   --  The question.
   Check (String_Field (Asked, "type") = "QuoteRequest", "request: type");
   Check (String_Field (Asked, "actor") = Alice, "request: actor");
   Check (String_Field (Asked, "object") = Post, "request: object");
   Check (First_To (Asked) = Bob, "request: to the quoted author alone");
   Check (String_Field (Asked, "id") = Quote & "/QuoteRequest", "request: id");
   Check (String_Field (Field (Asked, "instrument"), "content") = "look"
          and then not Has_Field (Field (Asked, "instrument"), "@context"),
          "request: the quote is inlined");
   Check (Write (Field (Asked, "@context")) = Write (Dasyure_Quotes.Context),
          "request: context");

   --  The answers.
   Check (String_Field (Yes, "type") = "Accept"
          and then String_Field (Yes, "result") = Stamp, "accept: stamp");
   Check (String_Field (No, "type") = "Reject"
          and then not Has_Field (No, "result"), "reject: no stamp");
   Check (String_Field (Yes, "id") /= String_Field (No, "id"), "answer: ids");
   for Answer of Answers loop
      Check (String_Field (Answer, "actor") = Bob, "answer: actor");
      Check (First_To (Answer) = Alice, "answer: to who asked");
      Check (String_Field (Field (Answer, "object"), "type") = "QuoteRequest"
             and then String_Field (Field (Answer, "object"), "id")
               = Quote & "/QuoteRequest"
             and then String_Field (Field (Answer, "object"), "actor") = Alice
             and then String_Field (Field (Answer, "object"), "object") = Post
             and then String_Field (Field (Answer, "object"), "instrument")
               = Quote,
             "answer: names the request, and embeds no post");
   end loop;

   --  Which quote an answer is about.
   Check (Asked_Quote (Asked) = Quote, "asked quote: inlined");
   Check (Asked_Quote (Field (Yes, "object")) = Quote, "asked quote: an id");
   Check (Asked_Quote (Create (Quote & "/QuoteRequest")) = Quote,
          "asked quote: the request's id alone");
   Check (Asked_Quote (Create (Quote)) = "", "asked quote: another id");
   Check (Asked_Quote (Create_Null) = "", "asked quote: nothing");

   --  Consent taken back.
   Check (String_Field (Back, "type") = "Delete"
          and then String_Field (Back, "actor") = Bob
          and then First_To (Back) = Alice
          and then String_Field (Back, "cc") = Bob & "/followers",
          "withdrawal: who and to whom");
   Check (String_Field (Field (Back, "object"), "id") = Stamp
          and then String_Field (Field (Back, "object"), "type")
            = "QuoteAuthorization"
          and then not Has_Field (Field (Back, "object"), "interactingObject")
          and then not Has_Field (Field (Back, "object"), "interactionTarget"),
          "withdrawal: the stamp, without the posts");

   --  The stamp on the post; it is no edit.
   Check (String_Field (Stamped, "quoteAuthorization") = Stamp, "stamped");
   Check (not Has_Field (Stamped, "updated"), "stamped: not edited");
   Check (not Has_Field (Note, "quoteAuthorization"), "the note is its own");
   Check (Write (With_Stamp (Stamped, "")) = Write (Note), "stamp removed");

   --  What a request may carry.
   Check (Is_Quote_By (Note, Alice, Post), "carried: a quote of the actor's");
   Check (not Is_Quote_By (Note, Bob, Post), "carried: somebody else's");
   Check (not Is_Quote_By (Note, Alice, Post & "0"), "carried: other post");
   Check (not Is_Quote_By (Create (Quote), Alice, Post), "carried: an id");
   Check (not Is_Quote_By
            (Read ("{""type"":""Note"",""id"":""https://else.example/1"","
                   & """attributedTo"":""" & Alice & """,""quote"":"""
                   & Post & """}"), Alice, Post),
          "carried: an id of another host");
   Check (Author_Of (Read ("{""attributedTo"":{""id"":""" & Bob & """}}")) = Bob
          and then Author_Of (Create_Null) = "", "author");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("quote consent: ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Quote_Consent_Selftest;
