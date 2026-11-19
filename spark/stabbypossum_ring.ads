--  A bounded FIFO in memory: the queue of each spool state kept in
--  memory (Stabbypossum_Spool_Queues), behind a protected object that
--  only excludes and waits.  What is proved, for every element type:
--
--    order    Take gives the element Put first, of those in the ring;
--    no loss  Put keeps every element there and adds one at the end;
--    no copy  Take removes exactly the first, and moves the rest up;
--    bound    Length never passes Capacity, and no index leaves the
--             store.
--
--  The model is Element_At (R, 1 .. Length (R)), the elements in the
--  order they will come out.  gnatprove proves a generic through an
--  instance: spark/stabbypossum_ring_proof.ads instantiates it on
--  Integer; the body does nothing with an element but copy it, so the
--  same proof holds for any.

generic
   type Element is private;
   Default  : Element;
   Capacity : Positive;
package Stabbypossum_Ring
  with SPARK_Mode
is

   type Ring is private;

   function Length (R : Ring) return Natural
     with Post => Length'Result <= Capacity;

   function Is_Empty (R : Ring) return Boolean is (Length (R) = 0);
   function Is_Full (R : Ring) return Boolean is (Length (R) = Capacity);

   function Element_At (R : Ring; Position : Positive) return Element
     with Pre => Position <= Length (R);

   function Empty return Ring
     with Post => Length (Empty'Result) = 0;

   procedure Put (R : in out Ring; Item : Element)
     with Pre  => not Is_Full (R),
          Post => Length (R) = Length (R'Old) + 1
                  and then Element_At (R, Length (R)) = Item
                  and then (for all P in 1 .. Length (R'Old) =>
                              Element_At (R, P) = Element_At (R'Old, P));

   procedure Take (R : in out Ring; Item : out Element)
     with Pre  => not Is_Empty (R),
          Post => Item = Element_At (R'Old, 1)
                  and then Length (R) = Length (R'Old) - 1
                  and then (for all P in 1 .. Length (R) =>
                              Element_At (R, P) = Element_At (R'Old, P + 1));

private

   subtype Index is Positive range 1 .. Capacity;
   type Store is array (Index) of Element;

   type Ring is record
      Data  : Store := [others => Default];
      Head  : Index := 1;
      Count : Natural range 0 .. Capacity := 0;
   end record;

   function Slot (R : Ring; Position : Positive) return Index is
     (Index (((R.Head - 1) + (Position - 1)) mod Capacity + 1))
     with Pre => Position <= Capacity;

   function Length (R : Ring) return Natural is (R.Count);

   function Element_At (R : Ring; Position : Positive) return Element is
     (R.Data (Slot (R, Position)));

end Stabbypossum_Ring;
