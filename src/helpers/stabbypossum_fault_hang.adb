with Ada.Environment_Variables;
with Ada.Real_Time;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with Stabbypossum_Log;

package body Stabbypossum_Fault_Hang is
   use Ada.Strings.Unbounded;
   use type Ada.Real_Time.Time;

   type Spec is record
      Used     : Boolean := False;
      Fired    : Boolean := False;
      At_Point : Point := List;
      Match    : Unbounded_String;
      From     : Ada.Real_Time.Time := Ada.Real_Time.Time_First;
      Hang_For : Duration := 0.0;
   end record;

   type Spec_List is array (1 .. Max_Specs) of Spec;

   --  Test-only: armed by a selftest or by the environment at start-up.
   --  Production never arms it and never enters it: Hang reads Armed and
   --  returns.
   Armed : Boolean := False with Atomic;
   Started_Count : Natural := 0 with Atomic;
   Ended_Count   : Natural := 0 with Atomic;

   protected Book is
      procedure Add (Item : Spec);
      procedure Clear;
      --  Takes the first armed spec this call matches, once.
      procedure Claim
        (At_Point : Point;
         Path     : String;
         Now      : Ada.Real_Time.Time;
         Hang_For : out Duration;
         Got      : out Boolean);
   private
      Specs : Spec_List;
   end Book;

   protected body Book is
      procedure Add (Item : Spec) is
      begin
         for S of Specs loop
            if not S.Used then
               S := Item;
               S.Used := True;
               return;
            end if;
         end loop;
      end Add;

      procedure Clear is
      begin
         Specs := [others => <>];
      end Clear;

      procedure Claim
        (At_Point : Point;
         Path     : String;
         Now      : Ada.Real_Time.Time;
         Hang_For : out Duration;
         Got      : out Boolean) is
      begin
         Hang_For := 0.0;
         Got := False;
         for S of Specs loop
            if S.Used and then not S.Fired
              and then S.At_Point = At_Point
              and then Now >= S.From
              and then (Length (S.Match) = 0
                        or else Ada.Strings.Fixed.Index
                          (Path, To_String (S.Match)) > 0)
            then
               --  A repeating point delays every call; the others fire once.
               S.Fired := At_Point /= Journal_Fsync_Slow;
               Hang_For := S.Hang_For;
               Got := True;
               return;
            end if;
         end loop;
      end Claim;
   end Book;

   procedure Arm
     (At_Point : Point;
      Match    : String;
      After    : Duration;
      Hang_For : Duration) is
   begin
      Book.Add
        ((Used     => True,
          Fired    => False,
          At_Point => At_Point,
          Match    => To_Unbounded_String (Match),
          From     => Ada.Real_Time.Clock + Ada.Real_Time.To_Time_Span (After),
          Hang_For => Hang_For));
      Armed := True;
   end Arm;

   procedure Disarm is
   begin
      Armed := False;
      Book.Clear;
   end Disarm;

   procedure Arm_From_Environment is
      Name : constant String := "STABBYPOSSUM_FAULT_HANG";
   begin
      if not Ada.Environment_Variables.Exists (Name) then
         return;
      end if;
      declare
         Value : constant String := Ada.Environment_Variables.Value (Name);
         First : Positive := Value'First;

         procedure One (Item : String) is
            C1 : constant Natural := Ada.Strings.Fixed.Index (Item, ":");
            C2 : constant Natural :=
              (if C1 = 0 then 0
               else Ada.Strings.Fixed.Index (Item (C1 + 1 .. Item'Last), ":"));
            C3 : constant Natural :=
              (if C2 = 0 then 0
               else Ada.Strings.Fixed.Index (Item (C2 + 1 .. Item'Last), ":"));
            Which : Point;
         begin
            if C3 = 0 then
               raise Constraint_Error;
            end if;
            declare
               Name_Of : constant String := Item (Item'First .. C1 - 1);
            begin
               if Name_Of = "list" then
                  Which := List;
               elsif Name_Of = "journal-fsync" then
                  Which := Journal_Fsync;
               elsif Name_Of = "journal-write" then
                  Which := Journal_Write;
               elsif Name_Of = "rename" then
                  Which := Rename;
               elsif Name_Of = "storage-write" then
                  Which := Storage_Write;
               elsif Name_Of = "hold" then
                  Which := Hold;
               elsif Name_Of = "journal-fsync-slow" then
                  Which := Journal_Fsync_Slow;
               else
                  raise Constraint_Error;
               end if;
            end;
            Arm (Which, Item (C1 + 1 .. C2 - 1),
                 Duration'Value (Item (C2 + 1 .. C3 - 1)),
                 Duration'Value (Item (C3 + 1 .. Item'Last)));
            Stabbypossum_Log.Warn_XULF
              (Context => "fs.fault-hang", Event => "armed",
               Reason  => "test-environment",
               File    => "src/helpers/stabbypossum_fault_hang.adb", Line => 1,
               Site    => "xulf-0d6b2e91-7c43-4a85-b1f0-9e3a5c7d2b64",
               Extra   => Stabbypossum_Log.Field ("spec", Item)
                 & Stabbypossum_Log.Field ("retry", "false"),
               Required_Fields => "spec,retry");
         end One;
      begin
         for Index in Value'Range loop
            if Value (Index) = ',' then
               One (Value (First .. Index - 1));
               First := Index + 1;
            end if;
         end loop;
         if First <= Value'Last then
            One (Value (First .. Value'Last));
         end if;
      end;
   exception
      when others =>
         Stabbypossum_Log.Error_XULF
           (Context => "fs.fault-hang", Event => "arm-failed",
            Reason  => "malformed-spec",
            File    => "src/helpers/stabbypossum_fault_hang.adb", Line => 1,
            Site    => "xulf-4a1e8c03-6d2f-4b97-a5c8-3e0f9b7d1a26",
            Extra   => Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "retry");
   end Arm_From_Environment;

   procedure Hang (At_Point : Point; Path : String) is
      Hang_For : Duration;
      Got      : Boolean;
   begin
      if not Armed then
         return;
      end if;
      Book.Claim (At_Point, Path, Ada.Real_Time.Clock, Hang_For, Got);
      if not Got then
         return;
      end if;
      Started_Count := Started_Count + 1;
      Stabbypossum_Log.Warn_XULF
        (Context => "fs.fault-hang", Event => "hang-begin",
         Reason  => "test-fault",
         File    => "src/helpers/stabbypossum_fault_hang.adb", Line => 1,
         Site    => "xulf-7e2c9a14-3b50-4d68-8f1a-c6d0e2b4a957",
         Extra   => Stabbypossum_Log.Field ("point", Point'Image (At_Point))
           & Stabbypossum_Log.Field ("path", Path)
           & Stabbypossum_Log.Field ("seconds", Natural (Hang_For))
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "point,path,seconds,retry");
      delay Hang_For;
      Ended_Count := Ended_Count + 1;
      Stabbypossum_Log.Warn_XULF
        (Context => "fs.fault-hang", Event => "hang-end",
         Reason  => "test-fault",
         File    => "src/helpers/stabbypossum_fault_hang.adb", Line => 1,
         Site    => "xulf-1b8f3d62-9a07-4c3e-b5d4-2f7e0a6c8b19",
         Extra   => Stabbypossum_Log.Field ("point", Point'Image (At_Point))
           & Stabbypossum_Log.Field ("path", Path)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "point,path,retry");
   end Hang;

   procedure Slow (At_Point : Point; Path : String) is
      Hang_For : Duration;
      Got      : Boolean;
   begin
      if not Armed then
         return;
      end if;
      Book.Claim (At_Point, Path, Ada.Real_Time.Clock, Hang_For, Got);
      if Got then
         delay Hang_For;
      end if;
   end Slow;

   function Cap_Of (State_Name : String) return Natural is
      Name : constant String := "STABBYPOSSUM_FAULT_CAPS";
   begin
      if not Ada.Environment_Variables.Exists (Name) then
         return 0;
      end if;
      declare
         Value : constant String := "," & Ada.Environment_Variables.Value (Name)
           & ",";
         Key : constant String := "," & State_Name & "=";
         At_Key : constant Natural := Ada.Strings.Fixed.Index (Value, Key);
      begin
         if At_Key = 0 then
            return 0;
         end if;
         declare
            From : constant Positive := At_Key + Key'Length;
            To : constant Natural :=
              Ada.Strings.Fixed.Index (Value (From .. Value'Last), ",") - 1;
         begin
            return Natural'Value (Value (From .. To));
         end;
      end;
   exception
      when others =>
         return 0;
   end Cap_Of;

   function Fails (At_Point : Point; Path : String) return Boolean is
      Hang_For : Duration;
      Got      : Boolean;
   begin
      if not Armed then
         return False;
      end if;
      Book.Claim (At_Point, Path, Ada.Real_Time.Clock, Hang_For, Got);
      if Got then
         Started_Count := Started_Count + 1;
         Ended_Count := Ended_Count + 1;
         Stabbypossum_Log.Warn_XULF
           (Context => "fs.fault-hang", Event => "fail",
            Reason  => "test-fault",
            File    => "src/helpers/stabbypossum_fault_hang.adb", Line => 1,
            Site    => "xulf-5c3e8a17-2f94-4b6d-9e0a-7d1b4c6f8a23",
            Extra   => Stabbypossum_Log.Field ("point", Point'Image (At_Point))
              & Stabbypossum_Log.Field ("path", Path)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "point,path,retry");
      end if;
      return Got;
   end Fails;

   function Started return Natural is (Started_Count);
   function Ended return Natural is (Ended_Count);

end Stabbypossum_Fault_Hang;
