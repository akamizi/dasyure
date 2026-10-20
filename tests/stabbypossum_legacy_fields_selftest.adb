with Ada.Text_IO;

with Stabbypossum_JSON;
with Stabbypossum_Legacy_Fields;
with Stabbypossum_Status_Projection;

--  Data an older release wrote is read under its old names, and moves to
--  the current ones when it is read or rewritten.
procedure Stabbypossum_Legacy_Fields_Selftest is
   use Stabbypossum_JSON;

   Old : Value := Read
     ("{""id"":""1"",""favourited"":false,""reblogged"":false,"
      & """xenomorph_starred_by"":[""viewer""],"
      & """xenomorph_reblogged_by"":[],"
      & """xenomorph_community"":[""@group@example.org""]}");
   Both : Value := Read
     ("{""instance_replies"":[""new""],""xenomorph_replies"":[""old""]}");
   Flags : Value := Read ("{""xenomorph_single_attempt"":true}");
begin
   pragma Assert
     (Stabbypossum_Legacy_Fields.Legacy ("instance_replies") = "xenomorph_replies");
   pragma Assert
     (Stabbypossum_Legacy_Fields.Legacy ("x-instance-ui") = "x-xenomorph-ui");
   pragma Assert (Stabbypossum_Legacy_Fields.Legacy ("plain") = "plain");
   pragma Assert (Stabbypossum_Legacy_Fields.Has (Flags, "instance_single_attempt"));
   pragma Assert (not Stabbypossum_Legacy_Fields.Has (Flags, "instance_placeholder"));

   --  Read for a viewer, an old projection shows what it holds, under the
   --  current names only.
   Stabbypossum_Status_Projection.Overlay_Viewer (Old, "viewer");
   pragma Assert (Boolean_Field (Old, "favourited"));
   pragma Assert (not Boolean_Field (Old, "reblogged"));
   pragma Assert (Has_Field (Old, "instance_starred_by"));
   pragma Assert (Has_Field (Old, "instance_community"));
   pragma Assert (not Has_Field (Old, "xenomorph_starred_by"));
   pragma Assert (not Has_Field (Old, "xenomorph_community"));

   --  The current name wins over the old one, which goes.
   Stabbypossum_Legacy_Fields.Upgrade_Projection (Both);
   pragma Assert (Write (Both) = "{""instance_replies"":[""new""]}");

   Ada.Text_IO.Put_Line ("legacy fields selftest: PASS");
end Stabbypossum_Legacy_Fields_Selftest;
