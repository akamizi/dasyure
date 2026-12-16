with Ada.Strings.Fixed;
with Dasyure_Legacy_Names;

package body Dasyure_Legacy_Fields is
   use Dasyure_Legacy_Names;
   use type Dasyure_JSON.Value_Kind;

   function Legacy (Name : String) return String is
      At_Word : constant Natural := Ada.Strings.Fixed.Index (Name, Current_Word);
   begin
      if At_Word = 0 then
         return Name;
      end if;
      return Name (Name'First .. At_Word - 1) & Legacy_Word
        & Name (At_Word + Current_Word'Length .. Name'Last);
   end Legacy;

   function Has (Object : Dasyure_JSON.Value; Name : String) return Boolean is
     (Dasyure_JSON.Kind (Object) = Dasyure_JSON.Object_Value
      and then (Dasyure_JSON.Has_Field (Object, Name)
                or else Dasyure_JSON.Has_Field (Object, Legacy (Name))));

   procedure Upgrade (Object : in out Dasyure_JSON.Value; Name : String) is
      Old_Name : constant String := Legacy (Name);
   begin
      if Dasyure_JSON.Kind (Object) /= Dasyure_JSON.Object_Value
        or else not Dasyure_JSON.Has_Field (Object, Old_Name)
      then
         return;
      end if;
      if not Dasyure_JSON.Has_Field (Object, Name) then
         Dasyure_JSON.Set_Field
           (Object, Name, Dasyure_JSON.Field (Object, Old_Name));
      end if;
      Dasyure_JSON.Unset_Field (Object, Old_Name);
   end Upgrade;

   procedure Upgrade_Projection (Object : in out Dasyure_JSON.Value) is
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
end Dasyure_Legacy_Fields;
