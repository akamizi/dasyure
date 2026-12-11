--  A receipt per remote inbox, its state in its name: written when the
--  job is published, renamed as it moves, counted into one colour.

with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with GNAT.MD5;

with Stabbypossum_Delivery_Receipts;
with Stabbypossum_JSON;
with Stabbypossum_Sanitization_Helpers;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;

procedure Stabbypossum_Delivery_Receipts_Selftest is
   package R renames Stabbypossum_Delivery_Receipts;
   package E renames Stabbypossum_Spool_Envelope_Helpers;
   package Q renames Stabbypossum_Spool_Helpers;
   package V2 renames Stabbypossum_Spool_Envelope.V2;
   use type Ada.Calendar.Time;
   use type R.Receipt_State;
   use type R.State_Counts;
   use type V2.Envelope_Status;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Base : constant String := Ada.Command_Line.Argument (1);
   Post : constant String := "https://here.example/alice/p/1";
   Post_MD5 : constant String := GNAT.MD5.Digest (Post);

   function Counts_Of (MD5 : String := Post_MD5) return R.State_Counts is
      Found : Boolean;
   begin
      return R.Count (Base, "alice", MD5, Found);
   end Counts_Of;

   function Make (Sending, Rate, Tarpit, Retry, Sent, Failed : Natural := 0)
     return R.State_Counts is
     [R.Sending => Sending, R.Rate => Rate, R.Tarpit => Tarpit,
      R.Retry => Retry, R.Sent => Sent, R.Failed => Failed];

   Queue_ID : constant String := "1788361234567890-02F";

   --  An output control as the publisher writes it.
   function Output (Message : Stabbypossum_JSON.Value;
                    Inbox : String) return String
   is
      Data    : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
      Payload : Unbounded_String;
      Status  : V2.Envelope_Status;
   begin
      Stabbypossum_JSON.Set_Field (Data, "message", Message);
      Stabbypossum_JSON.Set_Field (Data, "p_status", 0);
      Stabbypossum_JSON.Set_Field (Data, "no_retry", False);
      Stabbypossum_JSON.Set_Field (Data, "inbox", Inbox);
      Stabbypossum_JSON.Set_Field (Data, "target_actor", "");
      Stabbypossum_JSON.Set_Field (Data, "keyid", "https://here.example/alice");
      V2.Encode_Canonical
        (State                 => Q.V2_Tmp,
         Queue_ID              => Queue_ID,
         Logical_ID            => "",
         Scope                 => E.Global_Scope,
         Kind                  => E.Output_Job,
         UID                   => "alice",
         Source                => E.Internal_Source,
         Verified_Key_ID       => "",
         Created_Us            => 1_788_361_234_567_890,
         Due_Us                => 1_788_361_234_567_890,
         Retry_Count           => 0,
         Sanitization_Attempts => 0,
         Last_Result           => Stabbypossum_Sanitization_Helpers.Result_None,
         Data                  => Data,
         Payload               => Payload,
         Status                => Status);
      Check (Status = V2.Envelope_OK, "the output control encodes");
      return To_String (Payload);
   end Output;

   function Activity (Kind, ID : String; Object : String := "")
     return Stabbypossum_JSON.Value
   is
      Item : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
   begin
      Stabbypossum_JSON.Set_Field (Item, "type", Kind);
      Stabbypossum_JSON.Set_Field (Item, "id", ID);
      if Object /= "" then
         declare
            Note : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
         begin
            Stabbypossum_JSON.Set_Field (Note, "type", "Note");
            Stabbypossum_JSON.Set_Field (Note, "id", Object);
            Stabbypossum_JSON.Set_Field (Item, "object", Note);
         end;
      end if;
      return Item;
   end Activity;

   Inbox_A : constant String := "https://a.example/inbox";
   Inbox_B : constant String := "https://b.example/users/bob/inbox";
begin
   --  The name.
   declare
      When_It : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of
          (2026, 10, 29, 10, 15, 7, Time_Zone => 0);
      Name : constant String :=
        R.Receipt_Name (GNAT.MD5.Digest (Inbox_A), R.Tarpit, When_It);
      MD5   : String (1 .. 32);
      State : R.Receipt_State;
      Since : Ada.Calendar.Time;
      Valid : Boolean;
   begin
      Check (Name = GNAT.MD5.Digest (Inbox_A) & "_tarpit_20261029T101507Z.json",
             "the name: " & Name);
      R.Parse_Name (Name, MD5, State, Since, Valid);
      Check (Valid and then MD5 = GNAT.MD5.Digest (Inbox_A)
             and then State = R.Tarpit and then Since = When_It,
             "the name reads back");
      R.Parse_Name ("x_sent_20261029T101507Z.json", MD5, State, Since, Valid);
      Check (not Valid, "a short name is not a receipt");
      R.Parse_Name (GNAT.MD5.Digest (Inbox_A) & "_lost_20261029T101507Z.json",
                    MD5, State, Since, Valid);
      Check (not Valid, "an unknown state is not a receipt");
   end;

   --  The colour.
   Check (R.Colour (Make (Sent => 3)) = "green", "all sent: green");
   Check (R.Colour (Make (Sent => 10, Failed => 30)) = "green",
          "failed for good does not count");
   Check (R.Colour (Make (Sent => 91, Retry => 9)) = "green", "91%: green");
   Check (R.Colour (Make (Sent => 9, Retry => 1)) = "yellow", "90%: yellow");
   Check (R.Colour (Make (Sent => 3, Rate => 1)) = "yellow", "75%: yellow");
   Check (R.Colour (Make (Sent => 74, Tarpit => 26)) = "purple", "74%: purple");
   Check (R.Colour (Make (Sent => 1, Retry => 1)) = "purple", "50%: purple");
   Check (R.Colour (Make (Sent => 49, Sending => 51)) = "orange", "49%: orange");
   Check (R.Colour (Make (Sent => 3, Retry => 7, Failed => 5)) = "orange", "30%: orange");
   Check (R.Colour (Make (Sent => 29, Retry => 71)) = "blue", "29%: blue");
   Check (R.Colour (Make (Sent => 1, Rate => 9)) = "blue", "10%: blue");
   Check (R.Colour (Make (Sent => 9, Sending => 91)) = "red", "9%: red");
   Check (R.Colour (Make (Sending => 2, Retry => 1)) = "grey", "no outcome yet: grey");
   Check (R.Colour (Make (Sending => 2, Failed => 1)) = "red",
          "an outcome, none sent: red");
   Check (R.Colour (Make (Failed => 2)) = "red", "all failed: red");
   Check (R.Colour (Make) = "", "nothing: no colour");

   --  The activities that leave a receipt.
   Check (R.Post_ID (Activity ("Create", Post & "/activity", Post)) = Post,
          "a Create: its post");
   Check (R.Post_ID (Activity ("Announce", "https://here.example/alice/b/9")) =
            "https://here.example/alice/b/9", "an Announce: itself");
   Check (R.Post_ID (Activity ("Like", "https://here.example/alice/l/1")) = "",
          "a Like: none");
   Check (R.Post_ID (Activity ("Update", Post & "/u", Post)) = "", "an Update: none");

   --  The road of one inbox: the spool tells the receipt each folder.
   declare
      Payload : constant String :=
        Output (Activity ("Create", Post & "/activity", Post), Inbox_A);
      C : R.State_Counts;
   begin
      R.Follow (Base, Q.V2_Tmp, Queue_ID, Payload);
      Check (Counts_Of = Make (Sending => 1), "published: sending");
      R.Follow (Base, Q.V2_Validation, Queue_ID, Payload);
      Check (Counts_Of = Make (Sending => 1), "still sending");
      R.Follow (Base, Q.V2_Rate, Queue_ID, Payload);
      Check (Counts_Of = Make (Rate => 1), "in rate");
      R.Follow (Base, Q.V2_Tarpit, Queue_ID, Payload);
      Check (Counts_Of = Make (Tarpit => 1), "in tarpit");
      R.Follow (Base, Q.V2_Egress_3, Queue_ID, Payload);
      Check (Counts_Of = Make (Sending => 1), "leaving");
      R.Follow (Base, Q.V2_Deferred_3, Queue_ID, Payload);
      Check (Counts_Of = Make (Retry => 1), "failed once: retry");
      R.Follow (Base, Q.V2_Egress_3, Queue_ID, Payload);
      Check (Counts_Of = Make (Retry => 1), "sent again, still retry");
      R.Follow (Base, Q.V2_Sent, Queue_ID, Payload);
      C := Counts_Of;
      Check (C = Make (Sent => 1), "sent");
      Check (R.Deliveries_JSON (C)
               = "{""sending"":0,""rate"":0,""tarpit"":0,""retry"":0,"
                 & """sent"":1,""failed"":0,""colour"":""green""}",
             "the answer: " & R.Deliveries_JSON (C));
   end;

   --  A second inbox that fails; a Like leaves nothing.
   R.Follow (Base, Q.V2_Terminal, Queue_ID,
             Output (Activity ("Create", Post & "/activity", Post), Inbox_B));
   Check (Counts_Of = Make (Sent => 1, Failed => 1), "one sent, one failed");
   Check (R.Colour (Counts_Of) = "green", "the failed one does not count: green");
   R.Follow (Base, Q.V2_Tmp, Queue_ID,
             Output (Activity ("Like", "https://here.example/alice/l/1"), Inbox_A));
   Check (not Ada.Directories.Exists
            (Base & "/user/alice/receipts-v1/"
             & GNAT.MD5.Digest ("https://here.example/alice/l/1")),
          "a Like leaves none");
   declare
      Count : Natural := 0;
      procedure Each (Item : Ada.Directories.Directory_Entry_Type) is
         pragma Unreferenced (Item);
      begin
         Count := Count + 1;
      end Each;
   begin
      Ada.Directories.Search
        (Base & "/user/alice/receipts-v1/" & Post_MD5, "*.json",
         Process => Each'Access);
      Check (Count = 2, "one file per inbox:" & Count'Image);
   end;

   --  The purge takes a post whose newest receipt is past its days.
   declare
      Old_Post : constant String := "https://here.example/alice/p/old";
      Old_MD5  : constant String := GNAT.MD5.Digest (Old_Post);
   begin
      R.Note (Base, "alice", Old_Post, Inbox_A, R.Sent,
              Now => Ada.Calendar.Clock - 50.0 * 86_400.0);
      Check (Counts_Of (Old_MD5) = Make (Sent => 1), "an old receipt");
      R.Expire (Base, "alice", 45);
      Check (Counts_Of (Old_MD5) = Make, "past its days: gone");
      Check (Counts_Of = Make (Sent => 1, Failed => 1), "a new one stays");
   end;

   --  A deleted post takes its receipts.
   R.Remove (Base, "alice", Post_MD5);
   declare
      Found : Boolean;
      Ignored : constant R.State_Counts := R.Count (Base, "alice", Post_MD5, Found);
   begin
      Check (not Found, "removed with the post");
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("delivery receipts selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Delivery_Receipts_Selftest;
