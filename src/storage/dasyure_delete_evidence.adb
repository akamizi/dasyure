with Dasyure_JSON; use Dasyure_JSON;

with Dasyure_Inbound_Signature_Helpers;
with Dasyure_Quotes;
with Dasyure_Storage;

package body Dasyure_Delete_Evidence is
   use type Dasyure_JSON.Value_Kind;


   --  Read as Dasyure_Queue.Attributed_To reads the author of what
   --  arrives: the address, or the id of an object, or of the first
   --  Person of a list; the actor otherwise.  Read any other way, a post
   --  whose attributedTo is an object had no owner here, and its Delete,
   --  compared with the owner the Delete names, was refused for ever.
   function Owner_Of (Object : Dasyure_JSON.Value) return String is
      Attributed : constant Dasyure_JSON.Value :=
        (if Dasyure_JSON.Kind (Object) = Object_Value
           and then Has_Field (Object, "attributedTo")
         then Field (Object, "attributedTo")
         else Create_Null);
   begin
      case Dasyure_JSON.Kind (Attributed) is
         when String_Value =>
            if String'(Get (Attributed)) /= "" then
               return Get (Attributed);
            end if;
         when Object_Value =>
            return String_Field (Attributed, "id");
         when Array_Value =>
            declare
               Items : constant Dasyure_JSON.Value := Get (Attributed);
            begin
               for Index in 1 .. Length (Items) loop
                  declare
                     Item : constant Dasyure_JSON.Value := Get (Items, Index);
                  begin
                     if Dasyure_JSON.Kind (Item) = Object_Value
                       and then String_Field (Item, "type") = "Person"
                       and then String_Field (Item, "id") /= ""
                     then
                        return String_Field (Item, "id");
                     end if;
                  end;
               end loop;
            end;
         when others =>
            null;
      end case;
      return String_Field (Object, "actor");
   end Owner_Of;

   function Owner_Speaks_For (Object : Dasyure_JSON.Value) return Boolean is
     (Dasyure_JSON.Kind (Object) = Object_Value
      and then Dasyure_Inbound_Signature_Helpers.Same_Origin
        (String_Field (Object, "id"), Owner_Of (Object)));

   procedure Probe
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String;
      Object : out Dasyure_JSON.Value;
      State  : out Evidence_State)
   is
      Read_OK : Boolean := False;
      Path_Status : Dasyure_Storage.Object_Probe_Status :=
        Dasyure_Storage.Object_Indeterminate;
      Deleted : Boolean := False;
   begin
      Object := Dasyure_JSON.Create_Null;
      if ID /= "" then
         Read_OK := Dasyure_Storage.Get_Object (Config, ID, Object);
         if Read_OK then
            Path_Status := Dasyure_Storage.Object_Present;
            --  An erased post is gone from the moment its mark is
            --  written, before its tombstone: a worker that probes in
            --  between must not project it again.
            Deleted := String_Field (Object, "type") = "Tombstone"
              or else Dasyure_Storage.Is_Erased (Config, ID);
         else
            Path_Status := Dasyure_Storage.Probe_Object (Config, ID);
         end if;
      end if;
      State := Dasyure_Delete_Evidence_Helpers.Classify_Evidence
        (Read_Succeeded      => Read_OK,
         Storage_Path_Status => Path_Status,
         Object_Is_Tombstone => Deleted);
   exception
      when others =>
         Object := Dasyure_JSON.Create_Null;
         State := Evidence_Lookup_Error;
   end Probe;

   function Mark_Deleted
     (Config       : Dasyure_Server_Config.Server_Config;
      ID           : String;
      Existing     : Dasyure_JSON.Value;
      Owner        : String;
      Deleted_At   : String;
      Mutation_Key : String) return Boolean
   is
      Tombstone : Dasyure_JSON.Value := Create_Object;
      Existing_ID : constant String := String_Field (Existing, "id");
      Existing_Type : constant String := String_Field (Existing, "type");
   begin
      if ID = ""
        or else Dasyure_JSON.Kind (Existing) /= Dasyure_JSON.Object_Value
        or else Existing_ID /= ID
        or else Existing_Type = ""
        or else Existing_Type = "Tombstone"
        or else Owner = ""
        or else Owner_Of (Existing) /= Owner
        or else Deleted_At = ""
        or else Mutation_Key = ""
      then
         return False;
      end if;

      Dasyure_JSON.Set_Field (Tombstone, "id", ID);
      Tombstone := Dasyure_JSON.With_Field (Tombstone, "type", Dasyure_JSON.Create ("Tombstone"));
      Dasyure_JSON.Set_Field (Tombstone, "formerType", Existing_Type);
      Dasyure_JSON.Set_Field (Tombstone, "attributedTo", Owner);
      Dasyure_JSON.Set_Field (Tombstone, "deleted", Deleted_At);
      Dasyure_JSON.Set_Field (Tombstone, "instanceMutationKey", Mutation_Key);
      if not Dasyure_Storage.Overwrite_Object_Durable (Config, ID, Tombstone)
      then
         return False;
      end if;
      Dasyure_Quotes.Forget (Config, ID);
      return True;
   exception
      when others =>
         return False;
   end Mark_Deleted;

end Dasyure_Delete_Evidence;
