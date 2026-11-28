--  The federated timeline as one user sees it (doc/block-rules.md): the
--  worker marks, for an active user, the entries by an account they
--  blocked or boosted by one; a view is built, caught up with what comes
--  later, rebuilt after a block and after an unblock; a user who is not
--  active gets nothing done; another user's view is their own.

with Ada.Command_Line;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;

with Stabbypossum_Federated_View;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Local_Delivery; use Stabbypossum_Local_Delivery;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

procedure Stabbypossum_Federated_View_Selftest is
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Config : Stabbypossum_Server_Config.Server_Config;
   Alice  : Stabbypossum_Storage.User;
   Bob    : Stabbypossum_Storage.User;
   Known  : Stabbypossum_Federated_View.Views;
   Sequence : Natural := 0;

   Mallory : constant String := "https://remote.example/users/mallory";
   Carol   : constant String := "https://remote.example/users/carol";

   function Account (URI : String) return Value is
      Result : Value := Create_Object;
   begin
      Set_Field (Result, "uri", URI);
      return Result;
   end Account;

   --  An entry of the federated timeline by Author, a boost of Boosted's
   --  post when Boosted is not "".  Its served form, as Marked is asked.
   function Put (Name, Author : String; Boosted : String := "") return Value
   is
      ID         : constant String := "https://remote.example/post/" & Name;
      Projection : Value := Create_Object;
      Mutation   : Timeline_Mutation;
      Decode     : Decode_Status;
      Applied    : Apply_Status;
      Target     : constant Delivery_Target := Federated_Target (Config);
   begin
      Sequence := Sequence + 1;
      declare
         Key : constant String :=
           Ada.Strings.Fixed.Tail
             (Ada.Strings.Fixed.Trim (Natural'Image (1_700_000_000 + Sequence),
                                      Ada.Strings.Both)
              & "000000", 16, '0') & "-000";
      begin
         Set_Field (Projection, "id", Name);
         Set_Field (Projection, "uri", ID);
         Set_Field (Projection, "created_at", "2026-11-28T10:00:00.000Z");
         Set_Field (Projection, "account", Account (Author));
         if Boosted /= "" then
            declare
               Inner : Value := Create_Object;
            begin
               Set_Field (Inner, "id", Name & "-inner");
               Set_Field (Inner, "uri", ID & "-inner");
               Set_Field (Inner, "account", Account (Boosted));
               Set_Field (Projection, "reblog", Inner);
            end;
         end if;
         Create_Mutation
           (Target          => Target,
            Operation       => Upsert_Operation,
            Entry_Key       => Key,
            Mutation_Key    => Key,
            Entry_ID        => ID,
            Object_ID       => ID,
            Revision        => String'(GNAT.SHA256.Digest (Write (Projection))),
            Projection_Type => Status_Projection,
            Projection      => Projection,
            Result          => Mutation,
            Status          => Decode);
         Check (Decode = Decode_OK, "decode " & Name);
         Apply (Target, Mutation, Applied);
         Check (Applied = Mutation_Applied,
                "apply " & Name & " " & Apply_Status'Image (Applied));
      end;
      return Projection;
   end Put;

   function Marked (UID : String; Item : Value) return Boolean is
     (Stabbypossum_Federated_View.Marked (Config, UID, Item));

   Base : constant String := Ada.Command_Line.Argument (1);
begin
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Config.Host := To_Unbounded_String ("local.example");
   declare
      Password : Stabbypossum_Storage.Text;
   begin
      Check (Stabbypossum_Storage.Create_User (Config, "alice", Password),
             "create alice");
      Check (Stabbypossum_Storage.Create_User (Config, "bob", Password),
             "create bob");
   end;
   Check (Stabbypossum_Storage.Open_User (Config, "alice", Alice), "open alice");
   Check (Stabbypossum_Storage.Open_User (Config, "bob", Bob), "open bob");
   declare
      Records  : Natural;
      Recovery : Journal_Recovery_Status;
   begin
      Recover_Journal (Federated_Target (Config), Records, Recovery);
   end;

   declare
      By_Mallory : constant Value := Put ("one", Mallory);
      By_Carol   : constant Value := Put ("two", Carol);
      Boost      : constant Value := Put ("three", Carol, Boosted => Mallory);
   begin
      --  Built, with nothing blocked: nothing marked.
      Stabbypossum_Federated_View.Touch ("alice");
      Stabbypossum_Federated_View.Touch ("bob");
      Stabbypossum_Federated_View.Update (Config, Known);
      Check (not Marked ("alice", By_Mallory), "nothing blocked, nothing marked");

      --  Rebuilt after a block: the post and the boost of it.
      Check (Stabbypossum_Storage.Block_Actor (Alice, Mallory), "alice blocks");
      Stabbypossum_Federated_View.Update (Config, Known);
      Check (Marked ("alice", By_Mallory), "the blocked author's post is marked");
      Check (Marked ("alice", Boost), "a boost of the blocked author is marked");
      Check (not Marked ("alice", By_Carol), "another author is not marked");
      Check (not Marked ("bob", By_Mallory), "bob blocked nobody: unmarked for him");

      --  Caught up with what comes later.
      declare
         Later : constant Value := Put ("four", Mallory);
      begin
         Stabbypossum_Federated_View.Update (Config, Known);
         Check (Marked ("alice", Later), "a later post of the blocked author is marked");
         Check (Marked ("alice", By_Mallory), "the older mark stays");
      end;

      --  Rebuilt after the unblock: no mark left.
      Check (Stabbypossum_Storage.Unblock_Actor (Alice, Mallory), "alice unblocks");
      Stabbypossum_Federated_View.Update (Config, Known);
      Check (not Marked ("alice", By_Mallory), "unblocked: the mark is gone");
      Check (not Marked ("alice", Boost), "unblocked: the boost's mark is gone");

      --  Logged out: nothing is done for her.
      Stabbypossum_Federated_View.Forget ("alice");
      Check (Stabbypossum_Storage.Block_Actor (Alice, Mallory), "alice blocks again");
      declare
         Unseen : constant Value := Put ("five", Mallory);
      begin
         Stabbypossum_Federated_View.Update (Config, Known);
         Check (not Marked ("alice", Unseen), "not active: nothing marked");
         --  Back: the view is caught up and rebuilt.
         Stabbypossum_Federated_View.Touch ("alice");
         Stabbypossum_Federated_View.Update (Config, Known);
         Check (Marked ("alice", Unseen), "back: the new post is marked");
         Check (Marked ("alice", By_Mallory), "back: the old post is marked");
      end;
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("federated view selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Federated_View_Selftest;
