--  A counter delta for an entry the journal still holds but the pages no
--  longer show: the counter left with the entry, and the delta must be
--  acknowledged, not retried forever.  Production saw it come back as a
--  journal I/O error on every attempt.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;

with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Local_Delivery; use Stabbypossum_Local_Delivery;
with Stabbypossum_Local_Delivery_Helpers;
with Stabbypossum_Storage;

procedure Stabbypossum_Counter_Drop_Selftest is
   use type Ada.Directories.File_Kind;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Order_Key (Value : Natural) return String is
      Result    : String (1 .. 20) := (others => '0');
      Remaining : Natural := Value;
   begin
      Result (17) := '-';
      for Position in reverse 1 .. 16 loop
         Result (Position) :=
           Character'Val (Character'Pos ('0') + Remaining mod 10);
         Remaining := Remaining / 10;
      end loop;
      return Result;
   end Order_Key;

   Entry_ID  : constant String := "https://remote.example/objects/1";
   Object_ID : constant String := Entry_ID;

   procedure Upsert (Target : Delivery_Target) is
      Projection : Stabbypossum_JSON.Value := Create_Object;
      Mutation   : Timeline_Mutation;
      Decode     : Decode_Status;
      Applied    : Apply_Status;
   begin
      Set_Field (Projection, "id", "1");
      Set_Field (Projection, "uri", Object_ID);
      Create_Mutation
        (Target          => Target,
         Operation       => Upsert_Operation,
         Entry_Key       => Order_Key (1),
         Mutation_Key    => Order_Key (1),
         Entry_ID        => Entry_ID,
         Object_ID       => Object_ID,
         Revision        => GNAT.SHA256.Digest (Write (Projection)),
         Projection_Type => Status_Projection,
         Projection      => Projection,
         Result          => Mutation,
         Status          => Decode);
      Check (Decode = Decode_OK, "upsert decodes");
      Apply (Target, Mutation, Applied);
      Check (Applied = Mutation_Applied, "upsert applies");
   end Upsert;

   function Remove_Reblog (Target : Delivery_Target; Key : Natural)
     return Apply_Status
   is
      Mutation : Timeline_Mutation;
      Decode   : Decode_Status;
      Applied  : Apply_Status := Apply_Invalid_Mutation;
   begin
      Create_Mutation
        (Target          => Target,
         Operation       => Upsert_Operation,
         Entry_Key       => Order_Key (1),
         Mutation_Key    => Order_Key (Key),
         Entry_ID        => Entry_ID,
         Object_ID       => Object_ID,
         Revision        => "",
         Projection_Type => Status_Projection,
         Projection      => Create_Object,
         Result          => Mutation,
         Status          => Decode,
         Counter_Kind    => Stabbypossum_Local_Delivery_Helpers.Remove_Reblog,
         Counter_Value   => "@someone@remote.example");
      Check (Decode = Decode_OK, "delta decodes: " & Decode'Image);
      if Decode = Decode_OK then
         Apply (Target, Mutation, Applied);
      end if;
      return Applied;
   end Remove_Reblog;

   procedure Drop_Pages (Root : String) is
      procedure Visit (Item : Ada.Directories.Directory_Entry_Type) is
         Name : constant String := Ada.Directories.Full_Name (Item);
      begin
         if Ada.Directories.Simple_Name (Item) in "." | ".." then
            return;
         elsif Ada.Directories.Kind (Item) = Ada.Directories.Directory then
            Ada.Directories.Search
              (Name, "", Process => Visit'Access);
         elsif Ada.Directories.Simple_Name (Item) = "head.json" then
            Ada.Directories.Delete_File (Name);
         end if;
      end Visit;
   begin
      Ada.Directories.Search (Root, "", Process => Visit'Access);
   end Drop_Pages;

begin
   declare
      Root : constant String := Ada.Command_Line.Argument (1);
      Home : constant String := Ada.Directories.Compose (Root, "alice");
      User : Stabbypossum_Storage.User := (others => <>);
   begin
      Ada.Directories.Create_Path (Home);
      User.UID := To_Unbounded_String ("alice");
      User.Basedir := To_Unbounded_String (Home);
      declare
         Target   : constant Delivery_Target := User_Target (User, Home_Timeline);
         Records  : Natural;
         Recovery : Journal_Recovery_Status;
         First, Again : Apply_Status;
      begin
         Recover_Journal (Target, Records, Recovery);
         Upsert (Target);

         --  The entry leaves the pages; the journal still says it lives.
         Drop_Pages (Ada.Directories.Compose (Home, "timeline-v1"));

         First := Remove_Reblog (Target, 2);
         Ada.Text_IO.Put_Line ("first delta: " & First'Image);
         Check (First in Mutation_Applied | Mutation_Replayed | Mutation_Stale,
                "a delta for an entry out of the pages is acknowledged");

         Again := Remove_Reblog (Target, 2);
         Ada.Text_IO.Put_Line ("retried delta: " & Again'Image);
         Check (Again in Mutation_Applied | Mutation_Replayed | Mutation_Stale,
                "the same delta retried is acknowledged");
      end;
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("counter drop selftest OK");
   else
      Ada.Text_IO.Put_Line ("counter drop selftest FAILED:" & Failures'Image);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Counter_Drop_Selftest;
