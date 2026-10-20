with Ada.Environment_Variables;

package body Stabbypossum_FS_Test_Hooks is
   protected Controller is
      procedure Arm
        (Point      : Fault_Point;
         Occurrence : Positive);
      procedure Reset;
      procedure Test
        (Point   : Fault_Point;
         Tripped : out Boolean);
   private
      Armed_Point : Fault_Point := No_Fault;
      Remaining   : Natural := 0;
   end Controller;

   protected body Controller is
      procedure Arm
        (Point      : Fault_Point;
         Occurrence : Positive) is
      begin
         Armed_Point := Point;
         Remaining := Occurrence;
      end Arm;

      procedure Reset is
      begin
         Armed_Point := No_Fault;
         Remaining := 0;
      end Reset;

      procedure Test
        (Point   : Fault_Point;
         Tripped : out Boolean) is
      begin
         Tripped := False;
         if Armed_Point = Point and then Remaining > 0 then
            Remaining := Remaining - 1;
            if Remaining = 0 then
               Armed_Point := No_Fault;
               Tripped := True;
            end if;
         end if;
      end Test;
   end Controller;

   function Selftest_Enabled return Boolean is
   begin
      return Ada.Environment_Variables.Exists
        ("STABBYPOSSUM_ALLOW_SPOOL_SELFTEST")
        and then Ada.Environment_Variables.Value
          ("STABBYPOSSUM_ALLOW_SPOOL_SELFTEST") = "1";
   end Selftest_Enabled;

   procedure Arm
     (Point      : Fault_Point;
      Occurrence : Positive := 1) is
   begin
      if not Selftest_Enabled then
         raise Program_Error with "spool fault injection is disabled";
      end if;
      Controller.Arm (Point, Occurrence);
   end Arm;

   procedure Reset is
   begin
      Controller.Reset;
   end Reset;

   function Trip (Point : Fault_Point) return Boolean is
      Tripped : Boolean;
   begin
      Controller.Test (Point, Tripped);
      return Tripped;
   end Trip;
end Stabbypossum_FS_Test_Hooks;
