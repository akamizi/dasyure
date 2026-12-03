with Ada.Task_Attributes;

package body Stabbypossum_Remote_Failure is

   type Failure_Note is record
      Set    : Boolean := False;
      Dead   : Boolean := False;
      Length : Natural range 0 .. Max_Reason_Length := 0;
      Text   : String (1 .. Max_Reason_Length) := [others => ' '];
   end record;

   package Notes is new Ada.Task_Attributes
     (Attribute => Failure_Note, Initial_Value => (others => <>));

   procedure Clear is
   begin
      Notes.Set_Value ((others => <>));
   end Clear;

   procedure Note (Reason : String; Host : String) is
      Raw    : constant String := Reason & " " & Host;
      Result : Failure_Note;
   begin
      Result.Set := True;
      for C of Raw loop
         exit when Result.Length = Max_Reason_Length;
         Result.Length := Result.Length + 1;
         Result.Text (Result.Length) :=
           (if C in ' ' .. '~' then C else '?');
      end loop;
      Notes.Set_Value (Result);
   end Note;

   function Noted return Boolean is (Notes.Value.Set);

   procedure Note_Not_Contacted is
      Current : Failure_Note := Notes.Value;
   begin
      Current.Dead := True;
      Notes.Set_Value (Current);
   end Note_Not_Contacted;

   function Not_Contacted return Boolean is (Notes.Value.Dead);

   function Reason return String is
      Current : constant Failure_Note := Notes.Value;
   begin
      return Current.Text (1 .. Current.Length);
   end Reason;

end Stabbypossum_Remote_Failure;
