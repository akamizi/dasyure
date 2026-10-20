--  Focused regression test for Stabbypossum_XULF_Helpers.Masked.
--
--  This is a standalone driver (not wired into any .gpr Main) so it can be
--  compiled and run in isolation against just the two XULF helper units:
--
--    gnatmake -I spark spark/stabbypossum_xulf_helpers_selftest.adb \
--      -o /tmp/xulf_masked_selftest
--    /tmp/xulf_masked_selftest
--
--  It fails (non-zero exit status) if Masked ever leaks a real character
--  from its input, which is exactly the defect this test guards against:
--  a prior implementation filled the result with '*' and then overwrote
--  every odd-offset index with the real input character, leaking roughly
--  half of every secret's plaintext characters back into the log stream.

with Ada.Text_IO;
with Ada.Command_Line;

with Stabbypossum_XULF_Helpers;

procedure Stabbypossum_XULF_Helpers_Selftest is
   Failures : Natural := 0;

   procedure Check (Description : String; Passed : Boolean) is
   begin
      if Passed then
         Ada.Text_IO.Put_Line ("ok - " & Description);
      else
         Ada.Text_IO.Put_Line ("FAIL - " & Description);
         Failures := Failures + 1;
      end if;
   end Check;

   --  Returns True if no character of Secret appears anywhere in Output.
   --  This is a stronger check than "looks masked": it defeats both the
   --  original odd-offset leak and any other partial-reveal regression.
   function No_Character_Leaked
     (Secret : String; Output : String) return Boolean
   is
   begin
      for S_Index in Secret'Range loop
         for O_Index in Output'Range loop
            if Secret (S_Index) = Output (O_Index) then
               return False;
            end if;
         end loop;
      end loop;
      return True;
   end No_Character_Leaked;

   Known_Secret : constant String := "Tr0ub4dor&3-super-secret-token!!";
   Masked_Output : constant String :=
     Stabbypossum_XULF_Helpers.Masked (Known_Secret);

   All_Asterisks : Boolean := True;
begin
   for I in Masked_Output'Range loop
      if Masked_Output (I) /= '*' then
         All_Asterisks := False;
      end if;
   end loop;

   Check
     ("Masked output contains none of the secret's characters",
      No_Character_Leaked (Known_Secret, Masked_Output));

   Check
     ("Masked output is entirely asterisks",
      All_Asterisks);

   Check
     ("Masked output does not reveal the secret's length",
      Masked_Output'Length /= Known_Secret'Length);

   Check
     ("Masked of the empty string still leaks nothing",
      No_Character_Leaked ("", Stabbypossum_XULF_Helpers.Masked ("")));

   declare
      Numeric_Secret : constant String := "13579";
   begin
      Check
        ("Masked of a short numeric secret leaks nothing",
         No_Character_Leaked
           (Numeric_Secret, Stabbypossum_XULF_Helpers.Masked (Numeric_Secret)));
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("xulf-helpers-selftest: all checks passed");
   else
      Ada.Text_IO.Put_Line
        ("xulf-helpers-selftest: "
         & Natural'Image (Failures) & " check(s) failed");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_XULF_Helpers_Selftest;
