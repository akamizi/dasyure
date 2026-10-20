with Ada.Strings.Fixed;
with Stabbypossum_Legacy_Names;

package body Stabbypossum_Legacy_Fields is
   use Stabbypossum_Legacy_Names;
   use type Stabbypossum_JSON.Value_Kind;

   function Legacy (Name : String) return String is
      At_Word : constant Natural := Ada.Strings.Fixed.Index (Name, Current_Word);
   begin
      if At_Word = 0 then
         return Name;
      end if;
      return Name (Name'First .. At_Word - 1) & Legacy_Word
        & Name (At_Word + Current_Word'Length .. Name'Last);
   end Legacy;

   function Has (Object : Stabbypossum_JSON.Value; Name : String) return Boolean is
     (Stabbypossum_JSON.Kind (Object) = Stabbypossum_JSON.Object_Value
      and then (Stabbypossum_JSON.Has_Field (Object, Name)
                or else Stabbypossum_JSON.Has_Field (Object, Legacy (Name))));

   procedure Upgrade (Object : in out Stabbypossum_JSON.Value; Name : String) is
      Old_Name : constant String := Legacy (Name);
   begin
      if Stabbypossum_JSON.Kind (Object) /= Stabbypossum_JSON.Object_Value
        or else not Stabbypossum_JSON.Has_Field (Object, Old_Name)
      then
         return;
      end if;
      if not Stabbypossum_JSON.Has_Field (Object, Name) then
         Stabbypossum_JSON.Set_Field
           (Object, Name, Stabbypossum_JSON.Field (Object, Old_Name));
      end if;
      Stabbypossum_JSON.Unset_Field (Object, Old_Name);
   end Upgrade;

   procedure Upgrade_Projection (Object : in out Stabbypossum_JSON.Value) is
   begin
      Upgrade (Object, "instance_starred_by");
      Upgrade (Object, "instance_reblogged_by");
      Upgrade (Object, "instance_replies");
      Upgrade (Object, "instance_disliked_by");
      Upgrade (Object, "instance_community");
      Upgrade (Object, "instance_reason");
      Upgrade (Object, "instance_type");
      Upgrade (Object, "instance_source");
      Upgrade (Object, "instance_target");
   end Upgrade_Projection;
end Stabbypossum_Legacy_Fields;
