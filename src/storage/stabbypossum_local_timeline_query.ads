with Stabbypossum_JSON;

with Stabbypossum_Local_Delivery;

package Stabbypossum_Local_Timeline_Query is
   --  Read-only bridge for background/domain consumers which need canonical
   --  object identities rather than the consumer-ready projections stored in
   --  local_delivery.  It never inspects timeline paths or legacy .idx files.

   Max_Query_Items : constant Positive := 100_000;

   type Query_Status is
     (Query_Read,
      Query_Empty,
      Query_Invalid_Target,
      Query_Corrupt,
      Query_IO_Error,
      Query_Bound_Exceeded);

   procedure Read_URIs
     (Target    : Stabbypossum_Local_Delivery.Delivery_Target;
      Max_Items : Positive;
      URIs      : out Stabbypossum_JSON.Value;
      Has_More  : out Boolean;
      Status    : out Query_Status);
   --  URIs are returned newest first.  Max_Items is a hard memory/I/O bound;
   --  Has_More reports a clean truncation at that bound.

end Stabbypossum_Local_Timeline_Query;
