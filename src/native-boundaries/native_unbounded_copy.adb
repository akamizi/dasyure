with System.Storage_Elements;
package body Native_Unbounded_Copy is
   Chunk : constant := 65_536;

   procedure Copy
     (Source : Ada.Strings.Unbounded.Unbounded_String;
      Target : System.Address)
   is
      use Ada.Strings.Unbounded;
      use System.Storage_Elements;
      Total : constant Natural := Length (Source);
      First : Positive := 1;
   begin
      while First <= Total loop
         declare
            Last : constant Natural :=
              (if Total - First < Chunk then Total else First + Chunk - 1);
            Part : constant String := Slice (Source, First, Last);
            Into : String (Part'Range)
              with Import, Address => Target + Storage_Offset (First - 1);
         begin
            Into := Part;
            exit when Last = Total;
            First := Last + 1;
         end;
      end loop;
   end Copy;
end Native_Unbounded_Copy;
