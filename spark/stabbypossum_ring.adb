package body Stabbypossum_Ring
  with SPARK_Mode
is

   function Empty return Ring is
     (Data => [others => Default], Head => 1, Count => 0);

   procedure Put (R : in out Ring; Item : Element) is
   begin
      R.Data (Slot (R, R.Count + 1)) := Item;
      R.Count := R.Count + 1;
   end Put;

   procedure Take (R : in out Ring; Item : out Element) is
   begin
      Item := R.Data (R.Head);
      --  The slot holds nothing once taken, so a payload taken is not
      --  kept in memory until the slot comes round again.
      R.Data (R.Head) := Default;
      R.Head := (if R.Head = Capacity then 1 else R.Head + 1);
      R.Count := R.Count - 1;
   end Take;

end Stabbypossum_Ring;
