--  What became of each copy of a post of ours sent out: one file per
--  remote inbox, in the author's folder, its state in its name.  The job
--  delivering to that inbox is the only one that writes it, and no file
--  counts the others.  doc/delivery-receipts.md has the whole design.

with Ada.Calendar;

with Stabbypossum_JSON;
with Stabbypossum_Spool_Helpers;

package Stabbypossum_Delivery_Receipts is

   type Receipt_State is (Sending, Rate, Tarpit, Retry, Sent, Failed);
   type State_Counts is array (Receipt_State) of Natural;

   function State_Name (State : Receipt_State) return String;

   --  The state a job's receipt shows while the job is in Folder.
   function State_Of
     (Folder : Stabbypossum_Spool_Helpers.V2_Spool_State) return Receipt_State;

   --  "<inbox md5>_<state>_<since>.json", Since as YYYYMMDDTHHMMSSZ.
   function Receipt_Name
     (Inbox_MD5 : String;
      State     : Receipt_State;
      Since     : Ada.Calendar.Time) return String;

   procedure Parse_Name
     (Name      : String;
      Inbox_MD5 : out String;
      State     : out Receipt_State;
      Since     : out Ada.Calendar.Time;
      Valid     : out Boolean)
   with Pre => Inbox_MD5'Length = 32;

   --  The id the status is shown under: the post a Create carries, or
   --  the Announce itself.  "" for every other activity: it leaves no
   --  receipt.
   function Post_ID (Message : Stabbypossum_JSON.Value) return String;

   --  Writes the receipt of Inbox for Post_ID, or renames the one there
   --  into State.  Sending does not replace Retry: a delivery tried again
   --  is shown as one that failed once until its next answer.  A receipt
   --  that cannot be written is logged as an error; nothing is raised.
   procedure Note
     (Base, UID, Post_ID, Inbox : String;
      State                     : Receipt_State;
      Now                       : Ada.Calendar.Time := Ada.Calendar.Clock);

   --  Called by the spool once a control is in Folder: an output job
   --  that leaves a receipt notes the state Folder means for it.  Any
   --  other control is left alone, and nothing is raised.
   procedure Follow
     (Base     : String;
      Folder   : Stabbypossum_Spool_Helpers.V2_Spool_State;
      Queue_ID : String;
      Payload  : String);

   --  The receipts of a post, counted by state from their names.
   function Count
     (Base, UID, Post_MD5 : String;
      Found               : out Boolean) return State_Counts;

   --  By the share sent among the inboxes not failed for good: green
   --  over 90%, yellow from 75%, purple from 50%, orange from 30%, blue
   --  from 10%, red below; grey before any copy has an outcome.
   function Colour (Counts : State_Counts) return String;

   --  The answer of GET /api/v1/statuses/:id/deliveries.
   function Deliveries_JSON (Counts : State_Counts) return String;

   --  The folder of a post goes with the post.
   procedure Remove (Base, UID, Post_MD5 : String);

   --  The folders whose newest receipt is older than Days.
   procedure Expire
     (Base, UID : String;
      Days      : Positive;
      Now       : Ada.Calendar.Time := Ada.Calendar.Clock);

end Stabbypossum_Delivery_Receipts;
