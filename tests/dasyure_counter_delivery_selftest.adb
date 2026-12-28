--  A reply, a like or a boost adds one to the counters of its target in
--  every timeline.  A target whose id can be no timeline entry, such as
--  Bridgy's https://bsky.brid.gy/convert/ap/at://did:plc:.../..., has no
--  counter to change: that is nothing to do, not a failure to try again.
--  It was retried for hours, and the mention in such a reply, notified
--  after the counters, never was.
--
--  Runs against an empty directory given as the only argument.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Dasyure_Counter_Delivery;
with Dasyure_FS;
with Dasyure_Local_Delivery_Helpers; use Dasyure_Local_Delivery_Helpers;
with Dasyure_Server_Config;

procedure Dasyure_Counter_Delivery_Selftest is
   Root : constant String := Ada.Command_Line.Argument (1);

   Bridgy : constant String :=
     "https://bsky.brid.gy/convert/ap/at://did:plc:6x3nk7xc3y6tmhznbpo3kdgt/"
     & "app.bsky.feed.post/3n5qcamtmy22t";
   Plain  : constant String := "https://remote.example/users/bob/statuses/1";
   Reply  : constant String := "https://other.example/users/eve/statuses/2";

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   --  A server's data of its own for each case, with one account.
   function Fresh (Name : String) return Dasyure_Server_Config.Server_Config
   is
      Base   : constant String := Ada.Directories.Compose (Root, Name);
      Config : Dasyure_Server_Config.Server_Config;
   begin
      Ada.Directories.Create_Path (Base & "/user/alice");
      if not Dasyure_FS.Write_Text_File_Under
        (Base, Base & "/user/alice/user.json",
         "{""uid"":""alice"",""name"":""Alice"",""passwd"":""x"","
         & """published"":""2026-01-01T00:00:00Z"","
         & """public_key"":""k""}")
      then
         raise Program_Error with "cannot write the account";
      end if;
      Config.Basedir := To_Unbounded_String (Base);
      Config.Host := To_Unbounded_String ("here.example");
      return Config;
   end Fresh;

   --  The messages in the queues.
   function Queued
     (Config : Dasyure_Server_Config.Server_Config) return Natural
   is
      use Ada.Directories;
      Count : Natural := 0;

      procedure Walk (Folder : String) is
         Search : Search_Type;
         Item   : Directory_Entry_Type;
      begin
         Start_Search (Search, Folder, "*");
         while More_Entries (Search) loop
            Get_Next_Entry (Search, Item);
            if Simple_Name (Item) in "." | ".." then
               null;
            elsif Kind (Item) = Directory then
               Walk (Full_Name (Item));
            elsif Extension (Simple_Name (Item)) = "json" then
               Count := Count + 1;
            end if;
         end loop;
         End_Search (Search);
      end Walk;

      Spool : constant String := To_String (Config.Basedir) & "/spool";
   begin
      if Exists (Spool) then
         Walk (Spool);
      end if;
      return Count;
   end Queued;

   function Publish
     (Config    : Dasyure_Server_Config.Server_Config;
      Object_ID : String;
      Kind      : Counter_Delta_Kind := Add_Reply;
      Order_Key : String := "1788361234567890-02F") return Boolean
   is
     (Dasyure_Counter_Delivery.Publish
        (Config           => Config,
         Parent_Job_ID    => "0123456789abcdef0123456789abcdef",
         Parent_Order_Key => Order_Key,
         Object_ID        => Object_ID,
         Kind             => Kind,
         Member           => Reply));
begin
   declare
      Config : constant Dasyure_Server_Config.Server_Config :=
        Fresh ("bridgy");
   begin
      for Kind in Add_Star .. Counter_Delta_Kind'Last loop
         Check (Publish (Config, Bridgy, Kind),
                Counter_Name (Kind) & " on an id no entry can have is done");
      end loop;
      Check (Queued (Config) = 0, "nothing is queued for such an id");
   end;

   declare
      Config : constant Dasyure_Server_Config.Server_Config :=
        Fresh ("plain");
   begin
      Check (Publish (Config, Plain), "a reply to an ordinary post is counted");
      Check (Queued (Config) = 4,
             "federated, home, authored and groups each get it, not"
             & Natural'Image (Queued (Config)));
   end;

   declare
      Config : constant Dasyure_Server_Config.Server_Config :=
        Fresh ("fragment");
   begin
      Check (Publish (Config, Plain & "#note"),
             "an id with a fragment is counted too");
      Check (Queued (Config) = 4, "and reaches the four timelines");
   end;

   --  A delta that cannot be ordered is still a failure, whatever the id.
   declare
      Config : constant Dasyure_Server_Config.Server_Config :=
        Fresh ("unordered");
   begin
      Check (not Publish (Config, Plain, Order_Key => ""),
             "a delta with no key to order it is a failure");
   end;

   if Failures /= 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("counter delivery selftest: OK");
   end if;
end Dasyure_Counter_Delivery_Selftest;
