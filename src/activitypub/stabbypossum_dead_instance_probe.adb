with Ada.Containers.Indefinite_Vectors;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_Dead_Instances;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_JSON_Boundary;
with Stabbypossum_JSON_Helpers;
with Stabbypossum_Log;
with Stabbypossum_S2S_HTTP;
with Native_JSON_Values;
use type Native_JSON_Values.Value_Kind;

package body Stabbypossum_Dead_Instance_Probe is

   Probe_Timeout : constant Duration := 8.0;

   package Authority_Vectors is new Ada.Containers.Indefinite_Vectors
     (Index_Type => Positive, Element_Type => String);

   function Fetch_Object (URL, Label : String; Item : out Value) return Boolean
   is
      Response : constant Stabbypossum_S2S_HTTP.HTTP_Result :=
        Stabbypossum_S2S_HTTP.Plain_Get_JSON (URL, Timeout => Probe_Timeout);
      Payload  : Unbounded_String;
   begin
      Item := Create_Null;
      if Response.Status /= 200
        or else not Stabbypossum_JSON_Helpers.JSON_Accepted
          (Stabbypossum_JSON_Boundary.Roundtrip_Container_Payload
             (To_String (Response.Payload), Label, Payload))
      then
         return False;
      end if;
      Item := Read (To_String (Payload));
      return Kind (Item) = Object_Value;
   exception
      when others =>
         Item := Create_Null;
         return False;
   end Fetch_Object;

   function Lists_ActivityPub (Node : Value) return Boolean is
      Protocols : constant Value := Optional_Field (Node, "protocols");
   begin
      if Kind (Protocols) /= Array_Value then
         return False;
      end if;
      for Index in 1 .. Length (Protocols) loop
         declare
            Item : constant Value := Get (Protocols, Index);
         begin
            if Kind (Item) = String_Value
              and then String'(Get (Item)) = "activitypub"
            then
               return True;
            end if;
         end;
      end loop;
      return False;
   end Lists_ActivityPub;

   --  The nodeinfo document must live on the host we knocked on: a link
   --  elsewhere would let any host vouch for any other.
   function Speaks_ActivityPub (Authority : String) return Boolean is
      Base      : constant String := "https://" & Authority;
      Host      : constant String := Stabbypossum_Dead_Instances.Host_Of (Base);
      Discovery : Value;
   begin
      if not Fetch_Object
        (Base & "/.well-known/nodeinfo", "dead-instance-nodeinfo-discovery",
         Discovery)
      then
         return False;
      end if;
      declare
         Links : constant Value := Optional_Field (Discovery, "links");
      begin
         if Kind (Links) /= Array_Value then
            return False;
         end if;
         for Index in 1 .. Length (Links) loop
            declare
               Link : constant Value := Get (Links, Index);
               Rel  : constant String := String_Field (Link, "rel");
               Href : constant String := String_Field (Link, "href");
               Node : Value;
            begin
               if Ada.Strings.Fixed.Index (Rel, "nodeinfo") /= 0
                 and then Href'Length > 8
                 and then Href (Href'First .. Href'First + 7) = "https://"
                 and then Stabbypossum_Dead_Instances.Host_Of (Href) = Host
                 and then Fetch_Object (Href, "dead-instance-nodeinfo", Node)
                 and then Lists_ActivityPub (Node)
               then
                  return True;
               end if;
            end;
         end loop;
      end;
      return False;
   exception
      when others =>
         return False;
   end Speaks_ActivityPub;

   procedure Run is
      Authorities : Authority_Vectors.Vector;
      Raised      : Natural := 0;

      procedure Collect (Item : Stabbypossum_Dead_Instances.Dead_Host) is
      begin
         Authorities.Append (To_String (Item.Authority));
      end Collect;

      Scanned : constant Boolean :=
        Stabbypossum_Dead_Instances.Scan_Dead (Collect'Access);
   begin
      for Authority of Authorities loop
         if Speaks_ActivityPub (Authority)
           and then Stabbypossum_Dead_Instances.Resurrect
             (Authority, "nodeinfo-activitypub")
         then
            Raised := Raised + 1;
         end if;
      end loop;

      if not Scanned then
         Stabbypossum_Log.Error_XULF
           (Context => "instance.dead",
            Event   => "probe-incomplete",
            Reason  => "register-partly-read",
            File    => "src/activitypub/stabbypossum_dead_instance_probe.adb",
            Line    => 1,
            Site    => "xulf-c2b85e17-4f6a-4d09-9a3e-7d1f0b6c5a28",
            Extra   =>
              Stabbypossum_Log.Field ("probed", Natural (Authorities.Length))
              & Stabbypossum_Log.Field ("retry", "next-week"),
            Required_Fields => "probed,retry");
      end if;
      Stabbypossum_Log.Info_XULF
        (Context => "instance.dead",
         Event   => "probe-finished",
         Reason  => "weekly-probe",
         File    => "src/activitypub/stabbypossum_dead_instance_probe.adb",
         Line    => 1,
         Site    => "xulf-4e0a7c26-8d1b-4f93-b5e8-1a6c3d9f2b70",
         Extra   =>
           Stabbypossum_Log.Field ("probed", Natural (Authorities.Length))
           & Stabbypossum_Log.Field ("raised", Raised)
           & Stabbypossum_Log.Field ("retry", "false"),
         Required_Fields => "probed,raised,retry");
   end Run;

end Stabbypossum_Dead_Instance_Probe;
