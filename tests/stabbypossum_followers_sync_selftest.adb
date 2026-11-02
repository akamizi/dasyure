--  The FEP-8fcf digest: the SHA256 of each id, xored, in lowercase hex.
--  The expected values were computed apart, with Python's hashlib.

with Ada.Command_Line;
with Ada.Text_IO;

with Stabbypossum_Followers_Sync;

procedure Stabbypossum_Followers_Sync_Selftest is
   LF       : constant Character := ASCII.LF;
   Alice    : constant String := "https://here.example/users/alice";
   Bob      : constant String := "https://here.example/users/bob";
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function D (IDs : String) return String
     renames Stabbypossum_Followers_Sync.Digest;
begin
   Check (D ("") = (1 .. 64 => '0'), "nobody is all zeros");
   Check (D (Alice)
          = "7dcda2892c1faec2aba69468dfea3ac75279105f3db00c42581952cd6cbe59dc",
          "one id is its SHA256");
   Check (D (Alice & LF & Bob & LF)
          = "d4f1d49c05af2be805c59f528a83073bdc7b80b3c2e74f6e6a08c8cd6bf84df7",
          "two ids are xored");
   Check (D (Bob & LF & Alice) = D (Alice & LF & Bob), "order does not count");
   Check (D (Alice & LF & Alice) = D (""), "the same id twice cancels");
   if Failures > 0 then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("followers sync selftest ok");
   end if;
end Stabbypossum_Followers_Sync_Selftest;
