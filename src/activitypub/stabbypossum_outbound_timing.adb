with Ada.Task_Attributes;

package body Stabbypossum_Outbound_Timing is

   type Totals is record
      Resolve  : Duration := 0.0;
      HTTP     : Duration := 0.0;
      Requests : Natural := 0;
   end record;

   package Per_Task is new Ada.Task_Attributes (Totals, (others => <>));

   --  Tasks that never Reset keep adding: the sums stop at the top.
   function Plus (Left, Right : Duration) return Duration is
     (if Right <= 0.0 then Left
      elsif Left >= Duration'Last - Right then Duration'Last
      else Left + Right);

   function MS (Value : Duration) return Natural is
     (if Value <= 0.0 then 0
      elsif Value >= Duration (Natural'Last / 1_000) then Natural'Last
      else Natural (Value * 1_000));

   procedure Reset is
   begin
      Per_Task.Set_Value ((others => <>));
   end Reset;

   procedure Add_Resolve (Spent : Duration) is
      Now : Totals := Per_Task.Value;
   begin
      Now.Resolve := Plus (Now.Resolve, Spent);
      Per_Task.Set_Value (Now);
   end Add_Resolve;

   procedure Add_HTTP (Spent : Duration) is
      Now : Totals := Per_Task.Value;
   begin
      Now.HTTP := Plus (Now.HTTP, Spent);
      Now.Requests :=
        (if Now.Requests = Natural'Last then Now.Requests
         else Now.Requests + 1);
      Per_Task.Set_Value (Now);
   end Add_HTTP;

   function Resolve_MS return Natural is (MS (Per_Task.Value.Resolve));
   function HTTP_MS return Natural is (MS (Per_Task.Value.HTTP));
   function HTTP_Requests return Natural is (Per_Task.Value.Requests);

end Stabbypossum_Outbound_Timing;
