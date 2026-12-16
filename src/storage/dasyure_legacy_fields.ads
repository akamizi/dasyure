with Dasyure_JSON;

--  Reading what releases before 1.0.0 wrote: each name below has an older
--  twin carrying the old product's word (Dasyure_Legacy_Names).
--  Writers use the current name only; readers take either, and a value
--  rewritten moves to the current name.
package Dasyure_Legacy_Fields is

   --  The name an older release wrote for Name: the neutral word in it
   --  replaced by the old one.  instance_replies gives xenomorph_replies.
   function Legacy (Name : String) return String;

   --  Whether Object carries Name under either spelling.
   function Has (Object : Dasyure_JSON.Value; Name : String) return Boolean;

   --  Name moved off its older spelling: kept if present, else taken from
   --  the older one; the older one is dropped either way.
   procedure Upgrade (Object : in out Dasyure_JSON.Value; Name : String);

   --  Upgrade for every stored projection field that has an older twin.
   procedure Upgrade_Projection (Object : in out Dasyure_JSON.Value);
end Dasyure_Legacy_Fields;
