--  The first read of a wallet opens it, and opening derives the key
--  from the password: slow on purpose, and done holding the keystore
--  gate.  Production saw a signer that came while another wallet was
--  being opened give up after three half-second waits, and sign with
--  nothing.  Several wallets opened at once must all be read.

with Ada.Calendar;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Text_IO;

with GNAT.OS_Lib;

with Stabbypossum_Keystore_IO;

procedure Stabbypossum_Keystore_Contention_Selftest is
   use type Ada.Calendar.Time;

   Wallets : constant := 6;

   Root : constant String := Ada.Command_Line.Argument (1);
   --  Run with the directory alone, it creates the wallets, then runs
   --  itself again to read them from a process that has none open.
   Mode : constant String :=
     (if Ada.Command_Line.Argument_Count >= 2
      then Ada.Command_Line.Argument (2) else "create");

   function ID (N : Positive) return String is
     ("wallet" & Character'Val (Character'Pos ('0') + N));

   Failures : Natural := 0;
   pragma Atomic (Failures);

   task type Reader is
      entry Start (N : Positive);
   end Reader;

   task body Reader is
      Mine  : Positive;
      Began : Ada.Calendar.Time;
   begin
      accept Start (N : Positive) do
         Mine := N;
      end Start;
      Began := Ada.Calendar.Clock;
      declare
         Value : constant String :=
           Stabbypossum_Keystore_IO.Read_Key_Value
             (Root, ID (Mine), "password-" & ID (Mine), "secret");
      begin
         Ada.Text_IO.Put_Line
           (ID (Mine) & " read in"
            & Duration'Image (Ada.Calendar.Clock - Began) & " s");
         if Value /= "secret-" & ID (Mine) then
            Failures := Failures + 1;
            Ada.Text_IO.Put_Line ("FAIL: " & ID (Mine) & " read nothing");
         end if;
      end;
   end Reader;
begin
   if Mode = "create" then
      for N in 1 .. Wallets loop
         Ada.Directories.Create_Path (Root & "/user/" & ID (N));
         if not Stabbypossum_Keystore_IO.Create
             (Root, ID (N), "password-" & ID (N))
           or else not Stabbypossum_Keystore_IO.Add_Key_Value
             (Root, ID (N), "password-" & ID (N), "secret",
              "secret-" & ID (N))
         then
            Failures := Failures + 1;
            Ada.Text_IO.Put_Line ("FAIL: " & ID (N) & " not created");
         end if;
      end loop;
      if Failures = 0 then
         declare
            Arguments : GNAT.OS_Lib.Argument_List :=
              (1 => new String'(Root), 2 => new String'("read"));
         begin
            if GNAT.OS_Lib.Spawn
                (Ada.Command_Line.Command_Name, Arguments) /= 0
            then
               Failures := Failures + 1;
               Ada.Text_IO.Put_Line ("FAIL: the reading run failed");
            end if;
            for Argument of Arguments loop
               GNAT.OS_Lib.Free (Argument);
            end loop;
         end;
      end if;
   else
      --  A new process: no wallet is open, every read opens one.
      declare
         Readers : array (1 .. Wallets) of Reader;
      begin
         for N in Readers'Range loop
            Readers (N).Start (N);
         end loop;
      end;
   end if;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("keystore contention selftest OK (" & Mode & ")");
   else
      Ada.Text_IO.Put_Line
        ("keystore contention selftest FAILED:" & Failures'Image);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Keystore_Contention_Selftest;
