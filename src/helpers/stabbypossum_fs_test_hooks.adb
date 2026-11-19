with Ada.Environment_Variables;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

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

   protected Stalls is
      procedure Arm (Point : Stall_Point; Match : String; Seconds : Duration);
      --  The wait for Path at Point, 0.0 when none is armed for it.
      procedure Take (Point : Stall_Point; Path : String; Wait : out Duration);
   private
      Armed   : Boolean := False;
      At_Point : Stall_Point := Stall_Listing;
      Pattern : Ada.Strings.Unbounded.Unbounded_String;
      Length  : Duration := 0.0;
   end Stalls;

   protected body Stalls is
      procedure Arm (Point : Stall_Point; Match : String; Seconds : Duration) is
      begin
         Armed := True;
         At_Point := Point;
         Pattern := Ada.Strings.Unbounded.To_Unbounded_String (Match);
         Length := Seconds;
      end Arm;

      procedure Take (Point : Stall_Point; Path : String; Wait : out Duration) is
      begin
         Wait := 0.0;
         if Armed and then At_Point = Point
           and then Ada.Strings.Fixed.Index
             (Path, Ada.Strings.Unbounded.To_String (Pattern)) > 0
         then
            Armed := False;
            Wait := Length;
         end if;
      end Take;
   end Stalls;

   --  Set once a test arms anything.  Until then every spool step reads
   --  this flag and nothing else: the two controllers are never entered,
   --  so no state's step ever waits on another's here.
   Any_Armed : Boolean := False with Atomic;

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
      Any_Armed := True;
      Controller.Arm (Point, Occurrence);
   end Arm;

   procedure Reset is
   begin
      Controller.Reset;
   end Reset;

   function Trip (Point : Fault_Point) return Boolean is
      Tripped : Boolean;
   begin
      if not Any_Armed then
         return False;
      end if;
      Controller.Test (Point, Tripped);
      return Tripped;
   end Trip;

   procedure Arm_Stall
     (Point   : Stall_Point;
      Match   : String;
      Seconds : Duration) is
   begin
      if not Selftest_Enabled then
         raise Program_Error with "spool fault injection is disabled";
      end if;
      Any_Armed := True;
      Stalls.Arm (Point, Match, Seconds);
   end Arm_Stall;

   procedure Stall (Point : Stall_Point; Path : String) is
      Wait : Duration;
   begin
      if not Any_Armed then
         return;
      end if;
      Stalls.Take (Point, Path, Wait);
      if Wait > 0.0 then
         delay Wait;
      end if;
   end Stall;
end Stabbypossum_FS_Test_Hooks;
